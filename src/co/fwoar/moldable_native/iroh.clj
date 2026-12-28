(ns co.fwoar.moldable-native.iroh
  "HTTP over Iroh, in the JVM: an Iroh endpoint (computer.iroh:iroh, the Kotlin
  binding of iroh-ffi) that carries ordinary HTTP/1.1 — one request on each
  bidirectional stream, the client finishing its side when the request is written —
  to the same Ring handler the server's own port serves.

  The connection proves who is connecting: an endpoint's id is the public half of
  its secret key. The id selects a capability, and grants nothing itself:

    (serve! {:handler h :authorize (fn [endpoint-id] -> {:token t} or nil) …})

  A request from an endpoint `authorize` knows is given that endpoint's token as
  its Bearer authorization, whatever the client sent (its own Authorization and
  Cookie are dropped) — except on the open paths, asked with the client's own
  whoever asks, so that a paired device can pair again. A request from an endpoint it does not know reaches the
  handler only on one of `:open` paths (pairing), with the client's own
  authorization; anything else is refused here. Either way the handler is told the
  endpoint under `:co.fwoar.moldable/endpoint` — a key of the request map, which
  no HTTP client can set — so a capability's `endpoint` caveat can be checked.

  An endpoint asks the network for what it needs to be reached, whatever the
  preset: its port mapper asks the router for a port mapping (see `endpoint`), and
  it binds an IPv6 wildcard socket beside the address given. So only the operator
  starts one (`wiki serve --iroh`), and the loopback test runs only when asked
  (MOLDABLE_IROH_LIVE=1).

  The binding's asynchronous calls are Kotlin `suspend` functions: each takes a
  trailing Continuation, bridged here to a future (`await`). Some carry mangled
  names (an unsigned argument), so they are called by reflection, by name."
  (:refer-clojure :exclude [await])
  (:require [clojure.string :as str])
  (:import (computer.iroh EndpointAddr EndpointBuilder EndpointId EndpointTicket HomeRelayCallback RelayMode
                          SecretKey WatchHandle)
           (java.io ByteArrayInputStream ByteArrayOutputStream File InputStream OutputStream)
           (java.lang.reflect InvocationTargetException Method)
           (java.nio.charset StandardCharsets)
           (java.nio.file Files)
           (java.util Arrays)
           (java.util.concurrent CompletableFuture ExecutionException)
           (kotlin Unit)
           (kotlin.coroutines Continuation CoroutineContext)
           (kotlinx.coroutines Dispatchers)
           (kotlin.coroutines.intrinsics IntrinsicsKt)))

(set! *warn-on-reflection* true)

(def alpn "The protocol a moldable server's endpoint speaks." "moldable/http/1")

;; ------------------------------------------------------------ the binding

(defn- method ^Method [^Class c name n]
  (or (some (fn [^Method m]
              (when (and (= n (.getParameterCount m))
                         (or (= name (.getName m)) (str/starts-with? (.getName m) (str name "-"))))
                m))
            (.getMethods c))
      (throw (ex-info (str "no method " name " of " (.getName c)) {}))))

(defn- invoke [obj name & args]
  (try (.invoke (method (class obj) name (count args)) obj (object-array args))
       (catch InvocationTargetException e (throw (.getCause e)))))

(defn- result
  "A Kotlin Result as it reaches a Continuation: its value, or its failure thrown."
  [r]
  (if (= "kotlin.Result$Failure" (.getName (class r)))
    (throw (.get (.getField (class r) "exception") r))
    r))

(defn await
  "Call a suspend method of `obj` by name with `args`, and wait for what it gives."
  [obj name & args]
  (let [p    (CompletableFuture.)
        cont (reify Continuation
               ;; a dispatcher of its own: the binding's futures resume here, never
               ;; on the native library's callback thread
               ;; a dispatcher of its own: the binding's futures resume there, never
               ;; on the native library's callback thread (where they stall)
               (getContext [_] ^CoroutineContext (Dispatchers/getIO))
               (resumeWith [_ r] (try (.complete p (result r)) (catch Throwable t (.completeExceptionally p t)))))
        r    (apply invoke obj name (concat args [cont]))]
    (if (identical? r (IntrinsicsKt/getCOROUTINE_SUSPENDED))
      (try (.get p) (catch ExecutionException e (throw (.getCause e))))
      (result r))))

(defn- utf8 ^bytes [^String s] (.getBytes s StandardCharsets/UTF_8))

(defn secret-key
  "A new secret key's 32 bytes."
  ^bytes []
  (.toBytes ^SecretKey (.generate SecretKey/Companion)))

(defn endpoint-id
  "The endpoint id (64 hex characters) a secret key's endpoint has."
  [^bytes key]
  (str (.public ^SecretKey (.fromBytes SecretKey/Companion key))))

(defn endpoint
  "Bind an endpoint. opts: :secret-key (bytes; else a new one), :alpns (strings),
  :bind (\"host:port\"), :preset — :n0 (n0's relays and discovery: reachable from
  anywhere) or :local (no relay, no discovery). Either way the native library
  starts its port mapper, which asks the local network's router (UPnP, NAT-PMP,
  PCP) to map a port to the endpoint; this binding has no switch for it."
  [{:keys [secret-key alpns bind preset] :or {preset :local}}]
  (let [b (EndpointBuilder.)]
    (case preset
      :n0    (.applyN0 b)
      :local (do (.applyMinimal b) (.relayMode b (.disabled RelayMode/Companion))))
    (when bind (.bindAddr b bind))
    (when secret-key (.secretKey b secret-key))
    (.alpns b (mapv utf8 alpns))
    (await b "bind")))

(defn id-ticket
  "A ticket naming an endpoint id and, if it is known, the relay the endpoint is at
  home on — no address: a device goes to the relay at once, and finds the rest by n0's
  discovery (with no relay, only by discovery, which can be slow to answer off the
  endpoint's own network). What `wiki pair` shows, made with no endpoint bound."
  ([id] (id-ticket id nil))
  ([id relay]
   (str (.fromAddr EndpointTicket/Companion
                   (EndpointAddr. (.fromString EndpointId/Companion ^String id) (not-empty relay) [])))))

(defn relay-of
  "The relay a ticket names, or nil."
  [ticket]
  (not-empty (.relayUrl (.endpointAddr (.fromString EndpointTicket/Companion ^String ticket)))))

(defn ticket
  "An endpoint's ticket (its id and how to reach it), as text."
  [ep]
  (str (.fromAddr EndpointTicket/Companion ^EndpointAddr (invoke ep "addr"))))

;; ------------------------------------------------------------ HTTP/1.1

(defn- index-of ^long [^bytes bs ^bytes needle]
  (let [n (alength needle)]
    (loop [i 0]
      (cond (> (+ i n) (alength bs)) -1
            (every? #(= (aget bs (+ i %)) (aget needle %)) (range n)) i
            :else (recur (inc i))))))

(defn- parse-headers
  "Header lines -> {lower-case name value}, joining repeated fields with \", \"."
  [fields]
  (reduce (fn [m field]
            (if-let [[_ k v] (re-matches #"([^:]+):\s*(.*)" field)]
              (update m (str/lower-case (str/trim k)) #(if % (str % ", " (str/trim v)) (str/trim v)))
              m))
          {} fields))

(defn- parse-request-head
  "HTTP/1.1 request head text (without trailing \\r\\n\\r\\n) -> {:method :path :query :headers},
  or nil if malformed."
  [^String head]
  (let [[line & fields] (str/split head #"\r\n")
        [method target] (str/split (or line "") #" ")
        [path query]    (str/split (or target "/") #"\?" 2)]
    (when (and (not-empty method) (not-empty target))
      {:method method :path path :query query :headers (parse-headers fields)})))

(defn parse-request
  "A request's bytes -> {:method :path :query :headers {lower-case name value} :body
  bytes}, or nil if they are not one."
  [^bytes bs]
  (let [end (index-of bs (utf8 "\r\n\r\n"))]
    (when-not (neg? end)
      (when-let [req (parse-request-head (String. bs 0 (int end) StandardCharsets/ISO_8859_1))]
        (let [body (Arrays/copyOfRange bs (int (+ end 4)) (alength bs))
              body (if-let [n (some-> (get-in req [:headers "content-length"]) parse-long)]
                     (Arrays/copyOf body (int (min n (alength body))))
                     body)]
          (assoc req :body body))))))

(def ^:private reasons
  {200 "OK" 201 "Created" 204 "No Content" 301 "Moved Permanently" 302 "Found" 304 "Not Modified"
   400 "Bad Request" 401 "Unauthorized" 403 "Forbidden" 404 "Not Found" 405 "Method Not Allowed"
   413 "Payload Too Large" 500 "Internal Server Error" 501 "Not Implemented" 502 "Bad Gateway"})

(defn- body-bytes ^bytes [body]
  (cond
    (nil? body) (byte-array 0)
    (bytes? body) body
    (string? body) (utf8 body)
    (instance? InputStream body) (with-open [^InputStream in body] (.readAllBytes in))
    (instance? File body) (Files/readAllBytes (.toPath ^File body))
    (seq? body) (utf8 (apply str body))
    :else (throw (ex-info "a response body this transport cannot send" {:status 501}))))

(defn- response-head-bytes
  "HTTP/1.1 status line and headers up to the final \\r\\n."
  ^bytes [{:keys [status headers]} & {:keys [content-length]}]
  (let [out    (ByteArrayOutputStream.)
        status (or status 200)]
    (.write out (utf8 (str "HTTP/1.1 " status " " (reasons status "Status") "\r\n")))
    (doseq [[k v] (sort-by key headers)
            :when (not (#{"content-length" "transfer-encoding" "connection"} (str/lower-case (name k))))
            v (if (sequential? v) v [v])]
      (.write out (utf8 (str (name k) ": " v "\r\n"))))
    (when (some? content-length)
      (.write out (utf8 (str "Content-Length: " content-length "\r\n"))))
    (.write out (utf8 "Connection: close\r\n\r\n"))
    (.toByteArray out)))

(defn response-bytes
  "A Ring response as HTTP/1.1 bytes, its length given."
  ^bytes [{:keys [body] :as resp}]
  (let [payload (body-bytes body)
        out     (ByteArrayOutputStream.)]
    (.write out (response-head-bytes resp :content-length (alength payload)))
    (.write out payload)
    (.toByteArray out)))

(defn- parse-response-head
  "HTTP/1.1 response head text -> {:status :headers}."
  [^String head]
  (let [[line & fields] (str/split head #"\r\n")]
    {:status (parse-long (second (str/split line #" ")))
     :headers (parse-headers fields)}))

(defn parse-response
  "A response's bytes -> {:status :headers :body bytes}."
  [^bytes bs]
  (let [end (index-of bs (utf8 "\r\n\r\n"))]
    (when (neg? end)
      (throw (ex-info "malformed HTTP/1.1 response" {:status 502})))
    (assoc (parse-response-head (String. bs 0 (int end) StandardCharsets/ISO_8859_1))
           :body (Arrays/copyOfRange bs (int (+ end 4)) (alength bs)))))

(defn recv-input-stream
  "An InputStream reading incrementally from an Iroh RecvStream via `read`."
  (^InputStream [recv] (recv-input-stream recv 65536))
  (^InputStream [recv chunk-size]
   (let [buf    (atom nil)
         pos    (atom 0)
         chunk  (int chunk-size)
         closed (atom false)
         refill! (fn []
                   (when-not @closed
                     (let [^bytes bs (await recv "read" chunk)]
                       (if (or (nil? bs) (zero? (alength bs)))
                         false
                         (do (reset! buf bs) (reset! pos 0) true)))))]
     (proxy [InputStream] []
       (close [] (reset! closed true))
       (read
         ([]
          (loop []
            (let [^bytes b @buf p (long @pos)]
              (cond
                (and b (< p (alength b))) (do (swap! pos inc) (bit-and (int (aget b (int p))) 0xff))
                (refill!) (recur)
                :else -1))))
         ([^bytes dst off len]
          (if (zero? len)
            0
            (loop []
              (let [^bytes b @buf p (long @pos)]
                (if (and b (< p (alength b)))
                  (let [n (min (int len) (int (- (alength b) p)))]
                    (System/arraycopy b (int p) dst (int off) n)
                    (swap! pos + n)
                    n)
                  (if (refill!) (recur) -1)))))))))))

(defn send-output-stream
  "An OutputStream writing chunks incrementally to an Iroh SendStream via `writeAll`."
  ^OutputStream [send]
  (proxy [OutputStream] []
    (write
      ([b]
       (if (bytes? b)
         (let [^bytes bs b]
           (when (pos? (alength bs))
             (await send "writeAll" bs)))
         (let [bs (byte-array 1)]
           (aset-byte bs 0 (unchecked-byte (int b)))
           (await send "writeAll" bs))))
      ([^bytes bs off len]
       (when (pos? len)
         (await send "writeAll" (Arrays/copyOfRange bs (int off) (int (+ off len)))))))))

(defn- read-head-bytes
  "Read HTTP/1.1 head bytes up to \\r\\n\\r\\n (returns the head bytes including the
  trailing delimiter, or nil on EOF before the delimiter)."
  ^bytes [^InputStream in ^long limit]
  (let [out (ByteArrayOutputStream.)]
    (loop [state 0 count 0]
      (let [b (.read in)]
        (cond
          (neg? b) nil
          (>= count limit) (throw (ex-info "HTTP headers too large" {:status 413}))
          :else
          (do
            (.write out b)
            (let [next (long (case (int state)
                               0 (if (= b 13) 1 0)
                               1 (cond (= b 10) 2 (= b 13) 1 :else 0)
                               2 (if (= b 13) 3 0)
                               3 (cond (= b 10) 4 (= b 13) 1 :else 0)))]
              (if (= next 4)
                (.toByteArray out)
                (recur next (inc count))))))))))

(defn- read-exact-bytes ^bytes [^InputStream in ^long n]
  (let [bs (byte-array n)]
    (loop [off 0]
      (if (= off n)
        bs
        (let [r (.read in bs off (- n off))]
          (when (neg? r)
            (throw (ex-info "incomplete HTTP body" {:status 400})))
          (recur (+ off r)))))))

(defn- read-line-crlf ^String [^InputStream in ^long limit]
  (let [out (ByteArrayOutputStream.)]
    (loop [cr? false count 0]
      (let [b (.read in)]
        (cond
          (neg? b) (throw (ex-info "incomplete chunked HTTP body" {:status 400}))
          (>= count limit) (throw (ex-info "chunked body too large" {:status 413}))
          (and cr? (= b 10))
          (let [bs (.toByteArray out)]
            (String. bs 0 (dec (alength bs)) StandardCharsets/ISO_8859_1))
          :else
          (do (.write out b)
              (recur (= b 13) (inc count))))))))

(defn- read-chunked-bytes ^bytes [^InputStream in ^long limit]
  (let [out (ByteArrayOutputStream.)]
    (loop []
      (let [line (str/trim (first (str/split (read-line-crlf in limit) #";")))
            size (try (Long/parseLong line 16) (catch NumberFormatException _ nil))]
        (when (or (nil? size) (neg? size))
          (throw (ex-info "malformed chunk size" {:status 400})))
        (when (> (+ (.size out) size) limit)
          (throw (ex-info "request body too large" {:status 413})))
        (if (zero? size)
          (do (loop [] (when-not (= "" (read-line-crlf in 4096)) (recur)))
              (.toByteArray out))
          (let [^bytes chunk (read-exact-bytes in size)]
            (.write out chunk)
            (read-line-crlf in 16)
            (recur)))))))

(defn- read-bounded-bytes ^bytes [^InputStream in ^long limit]
  (let [out (ByteArrayOutputStream.)
        buf (byte-array 8192)]
    (loop []
      (let [r (.read in buf)]
        (cond
          (neg? r) (.toByteArray out)
          (> (+ (.size out) r) limit) (throw (ex-info "request body too large" {:status 413}))
          :else (do (.write out buf 0 r) (recur)))))))

(defn read-http-request
  "Read one HTTP/1.1 request incrementally from `in` without waiting for EOF when
  Content-Length, Transfer-Encoding: chunked, or a bodyless method determines length."
  ([^InputStream in] (read-http-request in (* 64 1024 1024)))
  ([^InputStream in ^long max-request]
   (when-let [^bytes head-bs (read-head-bytes in (min max-request 65536))]
     (when-let [req (parse-request-head (String. head-bs 0 (- (alength head-bs) 4) StandardCharsets/ISO_8859_1))]
       (let [rem (- max-request (alength head-bs))
             len (some-> (get-in req [:headers "content-length"]) parse-long)
             te  (some-> (get-in req [:headers "transfer-encoding"]) str/lower-case)
             body (cond
                    (and len (not (neg? len)))
                    (if (> len rem)
                      (throw (ex-info "request body too large" {:status 413}))
                      (read-exact-bytes in len))
                    (and te (str/includes? te "chunked"))
                    (read-chunked-bytes in rem)
                    (#{"GET" "HEAD" "DELETE" "OPTIONS"} (str/upper-case (:method req)))
                    (byte-array 0)
                    :else
                    (read-bounded-bytes in rem))]
         (assoc req :body body))))))

(defn read-http-response-stream
  "Read an HTTP/1.1 response status and headers from `in` -> {:status :headers :body in},
  where `:body` streams the remaining bytes from `in`."
  [^InputStream in]
  (let [^bytes head-bs (or (read-head-bytes in 65536)
                           (throw (ex-info "empty or truncated HTTP/1.1 response" {:status 502})))]
    (assoc (parse-response-head (String. head-bs 0 (- (alength head-bs) 4) StandardCharsets/ISO_8859_1))
           :body in)))

;; ------------------------------------------------------------ serving

(defn ring-request
  "What the handler is given for a request from `endpoint`: the request as Ring has
  it, the client's own Authorization and Cookie dropped and `token` (if any) given
  as its Bearer authorization — or, with `keep-auth?`, the client's own kept."
  [{:keys [method path query headers body]} endpoint token keep-auth?]
  (let [headers (cond-> headers
                  (not keep-auth?) (dissoc "authorization" "cookie")
                  token (assoc "authorization" (str "Bearer " token)))]
    {:server-port 0 :server-name "iroh" :remote-addr (str "iroh:" endpoint) :scheme :http
     :protocol "HTTP/1.1" :request-method (keyword (str/lower-case method))
     :uri path :query-string query :headers headers :body (ByteArrayInputStream. body)
     :co.fwoar.moldable/endpoint endpoint}))

(defn- refusal [status text]
  {:status status :headers {"content-type" "text/plain; charset=utf-8"} :body text})

(defn- timed
  "A response with how long handling its request took (since `t0`, nanoseconds) at the
  head of its Server-Timing, as `handle`: what a client tells from the network's share
  of its wait, and, beside a handler's own entries, from the handler's overhead."
  [resp t0]
  (let [ms (String/format java.util.Locale/ROOT "%.1f" (object-array [(/ (- (System/nanoTime) t0) 1e6)]))
        k  (or (some #(when (= "server-timing" (str/lower-case (name %))) %) (keys (:headers resp)))
               "Server-Timing")]
    (update-in resp [:headers k] #(str "handle;dur=" ms (when % (str ", " %))))))

(defn- gzip ^bytes [^bytes bs]
  (let [out (ByteArrayOutputStream.)]
    (with-open [z (java.util.zip.GZIPOutputStream. out)] (.write z bs))
    (.toByteArray out)))

(defn compressed
  "A response gzipped where its request asked (Accept-Encoding: gzip) and it is worth
  it: a body of a kilobyte or more, not already encoded, not a stream of events (read
  as it comes). Its body is bytes either way. Over a relay, or a phone's network, an
  answer's size is most of its wait, and the wiki's JSON shrinks about fourfold."
  [request resp]
  (let [header (fn [n] (some (fn [[k v]] (when (= n (str/lower-case (name k))) v)) (:headers resp)))
        body   (body-bytes (:body resp))]
    (if (and (some-> (get-in request [:headers "accept-encoding"]) (str/includes? "gzip"))
             (nil? (header "content-encoding"))
             (not (some-> (header "content-type") str (str/includes? "event-stream")))
             (>= (alength body) 1024))
      (-> resp
          (assoc :body (gzip body))
          (assoc-in [:headers "Content-Encoding"] "gzip")
          (assoc-in [:headers "Vary"] "Accept-Encoding"))
      (assoc resp :body body))))

(defn validated
  "A GET's answer with an ETag — a hash of its body, where it has none of its own — and,
  where the request already holds that version (If-None-Match), a 304 with nothing
  more: a device keeps what it was sent, and an answer that has not changed (the frame,
  the listing, a page) costs it one round trip and no bytes. The handler still runs:
  what it would answer is how the version is known."
  [request resp]
  (if-not (and (= :get (:request-method request)) (= 200 (or (:status resp) 200)))
    resp
    (let [header (fn [n] (some (fn [[k v]] (when (= n (str/lower-case (name k))) [k v])) (:headers resp)))
          body   (body-bytes (:body resp))
          etag   (or (second (header "etag"))
                     (str "\"" (subs (format "%064x" (BigInteger. 1 (.digest (java.security.MessageDigest/getInstance "SHA-256") body))) 0 32) "\""))
          resp   (cond-> (assoc resp :body body) (nil? (header "etag")) (assoc-in [:headers "ETag"] etag))
          held   (some-> (get-in request [:headers "if-none-match"]) (str/split #",") (->> (map str/trim) set))]
      (if (or (contains? held etag) (contains? held "*"))
        {:status 304 :headers {"ETag" etag}}
        resp))))

(defn- run-handler
  [handler request endpoint token keep-auth? t0 under]
  (let [r    (assoc (ring-request request endpoint token keep-auth?)
                    ;; the pairing the endpoint had when the request arrived: a handler that
                    ;; acts later asks whether it is still the one (held here, written nowhere)
                    :co.fwoar.moldable/pairing (:pairing under))
        resp (handler r)]
    (if (fn? (:co.fwoar.moldable/stream resp))
      (timed resp t0)
      (timed (compressed request (validated r resp)) t0))))

(defn handle-request
  "Dispatch a parsed HTTP/1.1 request from `endpoint` -> Ring response map (whose body
  is bytes unless `:co.fwoar.moldable/stream` is a streaming fn of OutputStream).
  `under` is what `authorize` said of the endpoint when the request arrived (it is
  handled later: its body is read first), where the caller knows; the handler is given
  that pairing with the request (`:co.fwoar.moldable/pairing`)."
  [{:keys [handler authorize open accept-client-auth?]} endpoint request & [under]]
  (try
    (let [t0        (System/nanoTime)
          known     (authorize endpoint)
          under     (or under known)
          open?     (contains? (set open) (:path request))
          has-auth? (or (not-empty (get-in request [:headers "authorization"]))
                        (not-empty (get-in request [:headers "cookie"])))]
      (cond
        (nil? request) (refusal 400 "not an HTTP/1.1 request")
        open? (run-handler handler request endpoint nil true t0 under)
        known (run-handler handler request endpoint (:token known) false t0 under)
        (and accept-client-auth? has-auth?) (run-handler handler request endpoint nil true t0 under)
        :else (refusal 403 "this device is not paired with this server")))
    (catch Throwable t
      (refusal (or (:status (ex-data t)) 500) (or (ex-message t) "error")))))

(defn respond
  "One request's bytes from `endpoint`, answered -> the response's bytes."
  [opts endpoint ^bytes bs]
  (let [resp (handle-request opts endpoint (parse-request bs))]
    (if-let [stream-fn (:co.fwoar.moldable/stream resp)]
      (let [out (ByteArrayOutputStream.)]
        (stream-fn out)
        (response-bytes (assoc (dissoc resp :co.fwoar.moldable/stream) :body (.toByteArray out))))
      (response-bytes resp))))

(defn- spawn [f] (.start (Thread/ofVirtual) ^Runnable f))

(defn write-http-response!
  "Write a Ring response map (buffered or `:co.fwoar.moldable/stream`) to `out`."
  [^OutputStream out resp]
  (if-let [stream-fn (:co.fwoar.moldable/stream resp)]
    (do (.write out (response-head-bytes resp))
        (.flush out)
        (stream-fn out)
        (.flush out))
    (do (.write out (response-bytes resp))
        (.flush out))))

(defn- serve-connection [opts conn]
  (let [endpoint (str (invoke conn "remoteId"))
        max-req  (long (:max-request opts (* 64 1024 1024)))]
    (loop []
      (when-let [bi (try (await conn "acceptBi") (catch Throwable _ nil))]
        (spawn (fn []
                 (try
                   (let [recv    (invoke bi "recv")
                         send    (invoke bi "send")
                         ;; (the pairing the request arrives under, before its body is read)
                         under   (or (try ((:authorize opts) endpoint) (catch Throwable _ nil)) {})
                         req     (try (read-http-request (recv-input-stream recv) max-req)
                                      (catch clojure.lang.ExceptionInfo e
                                        {::error (refusal (or (:status (ex-data e)) 400) (ex-message e))}))
                         resp    (or (::error req) (handle-request opts endpoint req under))]
                     (write-http-response! (send-output-stream send) resp)
                     (await send "finish"))
                   (catch Throwable _ nil))))
        (recur)))))

(defn- watch-relay
  "Tell `f` the relay `ep` is at home on, now if it has one and whenever it changes
  (on a thread of its own, never the native library's) -> the watch, to close."
  ^WatchHandle [ep f]
  (when-let [r (not-empty (.relayUrl ^EndpointAddr (invoke ep "addr")))] (f r))
  (invoke ep "watchHomeRelay"
          (reify HomeRelayCallback
            (onChange [_ relays _]
              (when-let [r (not-empty (first relays))] (.start (Thread/ofVirtual) ^Runnable (fn [] (f r))))
              Unit/INSTANCE))))

(defn serve!
  "Serve `handler` over Iroh -> {:id :ticket :endpoint :stop (fn [])}. opts: :handler,
  :authorize (fn [endpoint-id] -> {:token} or nil; with :pairing, what names the
  pairing the token is of, a request is given the one its endpoint had as it arrived:
  `handle-request`), :open (paths an unknown endpoint may ask: pairing), :secret-key,
  :bind, :preset (see `endpoint`), :on-relay (fn [url]: the relay the endpoint is at
  home on, when it is known and whenever it changes)."
  [{:keys [preset on-relay] :as opts}]
  (let [ep    (endpoint (assoc opts :alpns [alpn] :preset (or preset :local)))
        watch (when on-relay (watch-relay ep on-relay))]
    (spawn (fn []
             (loop []
               (when-let [incoming (try (await ep "acceptNext") (catch Throwable _ nil))]
                 (spawn (fn []
                          (try (serve-connection opts (await (await incoming "accept") "connect"))
                               (catch Throwable _ nil))))
                 (recur)))))
    {:id       (str (invoke ep "id"))
     :ticket   (ticket ep)
     :endpoint ep
     :stop     (fn []
                 (when watch (try (await watch "stop") (catch Throwable _ nil)) (.close watch))
                 (try (await ep "shutdown") (catch Throwable _ nil))
                 (.close ^java.lang.AutoCloseable ep))}))

;; ------------------------------------------------------------ asking

(defn request-bytes
  "Format an HTTP/1.1 request into bytes for transport over Iroh."
  ^bytes [{:keys [method target headers body]}]
  (let [out  (ByteArrayOutputStream.)
        ^bytes body (if (nil? body) (byte-array 0) (body-bytes body))
        has-body? (pos? (alength body))
        has-cl?   (some #(= "content-length" (str/lower-case (name %))) (keys headers))]
    (.write out (utf8 (str (str/upper-case (name (or method :get))) " " (or target "/") " HTTP/1.1\r\n")))
    (doseq [[k v] headers
            :let [lk (str/lower-case (name k))]
            :when (not (#{"connection" "transfer-encoding"} lk))
            v (if (sequential? v) v [v])]
      (.write out (utf8 (str (name k) ": " v "\r\n"))))
    (when (and has-body? (not has-cl?))
      (.write out (utf8 (str "Content-Length: " (alength body) "\r\n"))))
    (.write out (utf8 "Connection: close\r\n\r\n"))
    (when has-body? (.write out body))
    (.toByteArray out)))

(defn exchange-stream
  "Send one HTTP/1.1 request over an existing Iroh connection `conn` and return
  {:status :headers :body InputStream} (streaming without waiting for response EOF)."
  [conn req]
  (let [bi   (await conn "openBi")
        send (invoke bi "send")
        recv (invoke bi "recv")]
    (await send "writeAll" (request-bytes req))
    (await send "finish")
    (read-http-response-stream (recv-input-stream recv))))

(defn request
  "Ask a server over Iroh: from endpoint `ep` to `addr` (an EndpointAddr), the
  request's bytes -> the response, parsed. One connection per call: for tests and
  tools; a device keeps its connection."
  [ep ^EndpointAddr addr ^bytes bs]
  (let [conn (await ep "connect" addr (utf8 alpn))
        bi   (await conn "openBi")
        send (invoke bi "send")]
    (await send "writeAll" bs)
    (await send "finish")
    (parse-response (await (invoke bi "recv") "readToEnd" (int (* 256 1024 1024))))))

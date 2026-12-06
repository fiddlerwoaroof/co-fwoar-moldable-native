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
           (java.io ByteArrayInputStream ByteArrayOutputStream File InputStream)
           (java.lang.reflect InvocationTargetException Method)
           (java.nio.charset StandardCharsets)
           (java.nio.file Files)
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

(defn parse-request
  "A request's bytes -> {:method :path :query :headers {lower-case name value} :body
  bytes}, or nil if they are not one."
  [^bytes bs]
  (let [end (index-of bs (utf8 "\r\n\r\n"))]
    (when-not (neg? end)
      (let [[line & fields] (str/split (String. bs 0 (int end) StandardCharsets/ISO_8859_1) #"\r\n")
            [method target] (str/split (or line "") #" ")
            headers (reduce (fn [m field]
                              (if-let [[_ k v] (re-matches #"([^:]+):\s*(.*)" field)]
                                (update m (str/lower-case (str/trim k)) #(if % (str % ", " (str/trim v)) (str/trim v)))
                                m))
                            {} fields)
            body (java.util.Arrays/copyOfRange bs (int (+ end 4)) (alength bs))
            body (if-let [n (some-> (headers "content-length") parse-long)]
                   (java.util.Arrays/copyOf body (int (min n (alength body))))
                   body)
            [path query] (str/split (or target "/") #"\?" 2)]
        (when (and method target)
          {:method method :path path :query query :headers headers :body body})))))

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

(defn response-bytes
  "A Ring response as HTTP/1.1 bytes, its length given."
  ^bytes [{:keys [status headers body]}]
  (let [payload (body-bytes body)
        out (ByteArrayOutputStream.)
        status (or status 200)]
    (.write out (utf8 (str "HTTP/1.1 " status " " (reasons status "Status") "\r\n")))
    (doseq [[k v] (sort-by key headers)
            :when (not (#{"content-length" "transfer-encoding" "connection"} (str/lower-case (name k))))
            v (if (sequential? v) v [v])]
      (.write out (utf8 (str (name k) ": " v "\r\n"))))
    (.write out (utf8 (str "Content-Length: " (alength payload) "\r\nConnection: close\r\n\r\n")))
    (.write out payload)
    (.toByteArray out)))

(defn parse-response
  "A response's bytes -> {:status :headers :body bytes}."
  [^bytes bs]
  (let [end (index-of bs (utf8 "\r\n\r\n"))
        [line & fields] (str/split (String. bs 0 (int end) StandardCharsets/ISO_8859_1) #"\r\n")]
    {:status (parse-long (second (str/split line #" ")))
     :headers (into {} (keep #(when-let [[_ k v] (re-matches #"([^:]+):\s*(.*)" %)] [(str/lower-case k) v])) fields)
     :body (java.util.Arrays/copyOfRange bs (int (+ end 4)) (alength bs))}))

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

(defn respond
  "One request's bytes from `endpoint`, answered -> the response's bytes."
  [{:keys [handler authorize open]} endpoint ^bytes bs]
  (response-bytes
   (try
     (let [t0      (System/nanoTime)
           request (parse-request bs)
           known   (authorize endpoint)]
       (cond
         (nil? request) (refusal 400 "not an HTTP/1.1 request")
         ;; an open path (pairing) is asked with the client's own token, paired or not:
         ;; a device paired already pairs again with a new code (its token replaced)
         (contains? (set open) (:path request)) (let [r (ring-request request endpoint nil true)] (timed (compressed request (validated r (handler r))) t0))
         known (let [r (ring-request request endpoint (:token known) false)] (timed (compressed request (validated r (handler r))) t0))
         :else (refusal 403 "this device is not paired with this server")))
     (catch Throwable t
       (refusal (or (:status (ex-data t)) 500) (or (ex-message t) "error"))))))

(defn- spawn [f] (.start (Thread/ofVirtual) ^Runnable f))

(defn- serve-connection [opts conn]
  (let [endpoint (str (invoke conn "remoteId"))]
    (loop []
      (when-let [bi (try (await conn "acceptBi") (catch Throwable _ nil))]
        (spawn (fn []
                 (try
                   (let [request (await (invoke bi "recv") "readToEnd" (int (:max-request opts (* 64 1024 1024))))
                         send    (invoke bi "send")]
                     (await send "writeAll" (respond opts endpoint request))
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
  :authorize (fn [endpoint-id] -> {:token} or nil), :open (paths an unknown endpoint
  may ask: pairing), :secret-key, :bind, :preset (see `endpoint`), :on-relay (fn [url]:
  the relay the endpoint is at home on, when it is known and whenever it changes)."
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

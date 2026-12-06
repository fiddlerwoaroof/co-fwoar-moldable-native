(ns co.fwoar.moldable-native.iroh-test
  "HTTP over Iroh. What a request becomes, and who is given which token, is tested
  without an endpoint. The loopback test binds real endpoints (no relay, no
  discovery) — whose port mapper still asks the local network's router for a
  mapping — so it runs only when asked: MOLDABLE_IROH_LIVE=1."
  (:require [clojure.data.json :as json]
            [clojure.test :refer [deftest is testing]]
            [co.fwoar.moldable-native.iroh :as iroh]))

(defn- echo [request]
  {:status 200 :headers {"content-type" "application/json"}
   :body (json/write-str {"uri" (:uri request) "query" (:query-string request)
                          "authorization" (get-in request [:headers "authorization"])
                          "cookie" (get-in request [:headers "cookie"])
                          "endpoint" (:co.fwoar.moldable/endpoint request)
                          "body" (slurp (:body request))})})

(defn- http [method path headers body]
  (.getBytes (str method " " path " HTTP/1.1\r\n"
                  (apply str (for [[k v] headers] (str k ": " v "\r\n")))
                  (when body (str "Content-Length: " (count (.getBytes ^String body "UTF-8")) "\r\n"))
                  "\r\n" body)
             "UTF-8"))

(deftest http-1-1-is-read-and-written
  (is (= {:method "POST" :path "/api/x" :query "a=1" :headers {"host" "h" "x-y" "1, 2" "content-length" "2"}}
         (dissoc (iroh/parse-request (http "POST" "/api/x?a=1" [["Host" "h"] ["X-Y" "1"] ["x-y" "2"]] "ok")) :body)))
  (is (= "ok" (String. ^bytes (:body (iroh/parse-request (http "POST" "/" [] "ok"))) "UTF-8")))
  (let [r (iroh/parse-response (iroh/response-bytes {:status 404 :headers {"x-a" ["1" "2"]} :body "gone"}))]
    (is (= 404 (:status r)))
    (is (= "4" (get-in r [:headers "content-length"])))
    (is (= "gone" (String. ^bytes (:body r) "UTF-8")))))

(deftest a-ticket-names-an-endpoint
  ;; (made with no endpoint bound: nothing is asked of the network)
  (let [id (iroh/endpoint-id (iroh/secret-key))
        t  (iroh/id-ticket id)]
    (is (re-matches #"endpoint[a-z0-9]+" t))
    (is (= id (str (.id (.endpointAddr (.fromString computer.iroh.EndpointTicket/Companion ^String t))))))
    (is (nil? (iroh/relay-of t)))
    (testing "and, if it is known, the relay it is at home on"
      (let [r "https://use1-1.relay.n0.iroh-canary.iroh.link./"
            t (iroh/id-ticket id r)]
        (is (= r (iroh/relay-of t)))
        (is (= id (str (.id (.endpointAddr (.fromString computer.iroh.EndpointTicket/Companion ^String t))))))
        (is (= t (iroh/id-ticket id r)) "the same each time")
        (is (= (iroh/id-ticket id) (iroh/id-ticket id "")) "an empty relay is none")))))

(deftest who-is-given-which-token
  (let [opts {:handler echo :open ["/api/pair"]
              :authorize (fn [id] (when (= id "phone") {:token "the-phones-token"}))}
        ask  (fn [endpoint method path headers body]
               (let [r (iroh/parse-response (iroh/respond opts endpoint (http method path headers body)))]
                 (assoc r :json (try (json/read-str (String. ^bytes (:body r) "UTF-8")) (catch Exception _ nil)))))]
    (testing "a paired device: its token, whatever it sent; the endpoint in a key no header can set"
      (is (= {"uri" "/api/ui" "query" "x=1" "authorization" "Bearer the-phones-token" "cookie" nil
              "endpoint" "phone" "body" ""}
             (:json (ask "phone" "GET" "/api/ui?x=1" [["Authorization" "Bearer forged"] ["Cookie" "wiki_cap=stolen"]
                                                      ["X-Moldable-Endpoint" "someone-else"]] nil)))))
    (testing "a body crosses"
      (is (= "{\"a\":1}" (get-in (ask "phone" "POST" "/api/reply" [] "{\"a\":1}") [:json "body"]))))
    (testing "an endpoint the server does not know reaches only the open paths, with its own token"
      (is (= 403 (:status (ask "stranger" "GET" "/api/ui" [["Authorization" "Bearer forged"]] nil))))
      (let [{:keys [status json]} (ask "stranger" "POST" "/api/pair" [["Authorization" "Bearer pairing-token"]] "{}")]
        (is (= 200 status))
        (is (= ["Bearer pairing-token" "stranger"] [(json "authorization") (json "endpoint")]))))
    (testing "a paired device pairing again presents its new code, not its token"
      (is (= "Bearer new-pairing-token"
             (get-in (ask "phone" "POST" "/api/pair" [["Authorization" "Bearer new-pairing-token"]] "{}")
                     [:json "authorization"]))))
    (testing "what is not a request, and a handler that fails, are answered"
      (is (= 400 (:status (iroh/parse-response (iroh/respond opts "phone" (.getBytes "nonsense" "UTF-8"))))))
      (is (= 500 (:status (iroh/parse-response (iroh/respond (assoc opts :handler (fn [_] (throw (Exception. "boom"))))
                                                             "phone" (http "GET" "/" [] nil)))))))))

(deftest a-device-is-given-its-capability-and-nothing-else
  ;; real endpoints over loopback: only when asked (their port mapper asks the router)
  (when (= "1" (System/getenv "MOLDABLE_IROH_LIVE"))
  (let [phone-key (iroh/secret-key)
        phone-id  (iroh/endpoint-id phone-key)
        server    (iroh/serve! {:handler echo :preset :local :bind "127.0.0.1:0"
                                :authorize (fn [id] (when (= id phone-id) {:token "the-phones-token"}))
                                :open ["/api/pair"]})
        phone     (iroh/endpoint {:secret-key phone-key :preset :local :bind "127.0.0.1:0" :alpns [iroh/alpn]})
        stranger  (iroh/endpoint {:preset :local :bind "127.0.0.1:0" :alpns [iroh/alpn]})
        addr      (.addr ^computer.iroh.Endpoint (:endpoint server))
        ask       (fn [ep method path headers body]
                    (let [r (iroh/request ep addr (http method path headers body))]
                      (assoc r :json (try (json/read-str (String. ^bytes (:body r) "UTF-8")) (catch Exception _ nil)))))]
    (try
      (is (re-matches #"[0-9a-f]{64}" (:id server)))
      (is (= (:id server) (iroh/endpoint-id (.toBytes ^computer.iroh.SecretKey (.secretKey ^computer.iroh.Endpoint (:endpoint server)))))
          "the id is the public half of the key")
      (testing "a paired device: its token, whatever it sent"
        (let [{:keys [status json]} (ask phone "GET" "/api/ui?x=1" [["Authorization" "Bearer forged"] ["Cookie" "wiki_cap=stolen"]] nil)]
          (is (= 200 status))
          (is (= {"uri" "/api/ui" "query" "x=1" "authorization" "Bearer the-phones-token" "cookie" nil
                  "endpoint" phone-id "body" ""}
                 json))))
      (testing "a body crosses"
        (is (= "{\"a\":1}" (get-in (ask phone "POST" "/api/reply" [] "{\"a\":1}") [:json "body"]))))
      (testing "an endpoint the server does not know reaches only the open paths, with its own token"
        (is (= 403 (:status (ask stranger "GET" "/api/ui" [["Authorization" "Bearer forged"]] nil))))
        (let [{:keys [status json]} (ask stranger "POST" "/api/pair" [["Authorization" "Bearer pairing-token"]] "{}")]
          (is (= 200 status))
          (is (= "Bearer pairing-token" (json "authorization")))
          (is (= (str (.id ^computer.iroh.Endpoint stranger)) (json "endpoint")))))
      (finally
        ((:stop server))
        (.close ^java.lang.AutoCloseable phone)
        (.close ^java.lang.AutoCloseable stranger))))))

(deftest handling-is-timed
  (let [opts   {:open [] :authorize (constantly {:token "t"})}
        timing (fn [handler]
                 (get-in (iroh/parse-response (iroh/respond (assoc opts :handler handler) "phone" (http "GET" "/" [] nil)))
                         [:headers "server-timing"]))]
    (testing "the handler's whole time, as `handle`, before its own entries"
      (is (re-matches #"handle;dur=\d+\.\d, draw;dur=1\.0"
                      (timing (fn [_] {:status 200 :headers {"Server-Timing" "draw;dur=1.0"} :body "x"})))))
    (testing "alone, where the handler says nothing"
      (is (re-matches #"handle;dur=\d+\.\d" (timing (fn [_] {:status 200 :body "x"})))))))

(deftest an-answer-is-gzipped-when-asked
  (let [big    (apply str (repeat 200 "the wiki, compressed: "))
        gunzip (fn [^bytes bs] (String. (.readAllBytes (java.util.zip.GZIPInputStream. (java.io.ByteArrayInputStream. bs))) "UTF-8"))
        ask    (fn [accept body & [type]]
                 (iroh/compressed {:headers (cond-> {} accept (assoc "accept-encoding" accept))}
                                  {:status 200 :headers {"Content-Type" (or type "application/json")} :body body}))]
    (testing "asked, and worth it: gzipped, and said so"
      (let [r (ask "gzip, deflate" big)]
        (is (= "gzip" (get-in r [:headers "Content-Encoding"])))
        (is (< (alength ^bytes (:body r)) (count big)))
        (is (= big (gunzip (:body r))))))
    (testing "not asked, too small, or a stream of events: as it was, as bytes"
      (doseq [r [(ask nil big) (ask "gzip" "small") (ask "gzip" big "text/event-stream; charset=utf-8")]]
        (is (nil? (get-in r [:headers "Content-Encoding"])))
        (is (bytes? (:body r)))))
    (testing "already encoded: left alone"
      (is (= "br" (get-in (iroh/compressed {:headers {"accept-encoding" "gzip"}}
                                           {:status 200 :headers {"content-encoding" "br"} :body big})
                          [:headers "content-encoding"]))))))

(deftest an-answer-held-already-is-not-sent-again
  (let [get*  (fn [held] {:request-method :get :headers (cond-> {} held (assoc "if-none-match" held))})
        ok    {:status 200 :headers {"Content-Type" "application/json"} :body "{\"a\":1}"}
        first (iroh/validated (get* nil) ok)
        etag  (get-in first [:headers "ETag"])]
    (testing "a GET's answer is given a version: a hash of its body, the same each time"
      (is (re-matches #"\"[0-9a-f]{32}\"" etag))
      (is (= etag (get-in (iroh/validated (get* nil) ok) [:headers "ETag"])))
      (is (not= etag (get-in (iroh/validated (get* nil) (assoc ok :body "{\"a\":2}")) [:headers "ETag"]))))
    (testing "asked again holding it: 304, nothing more"
      (let [r (iroh/validated (get* (str "\"other\", " etag)) ok)]
        (is (= 304 (:status r)))
        (is (nil? (:body r)))
        (is (= etag (get-in r [:headers "ETag"])))))
    (testing "a version the handler gave is kept, and honoured"
      (is (= 304 (:status (iroh/validated (get* "\"g7\"") (assoc-in ok [:headers "ETag"] "\"g7\""))))))
    (testing "a write, or a refusal, is answered as it was"
      (is (= 200 (:status (iroh/validated {:request-method :post :headers {"if-none-match" etag}} ok))))
      (is (= 404 (:status (iroh/validated (get* etag) {:status 404 :body "gone"})))))))

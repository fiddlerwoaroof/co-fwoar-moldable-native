(ns co.fwoar.moldable-native.catch-up-test
  "The copy brought along with the core deciding every step (loop/catch-up, the core's
  `syncStep`): what to ask, when to ask for the whole, how long a walk may go on, what
  ends it — a port carries the requests and nothing more. The decisions are tested as
  the function they are, and then against the core as built, with node in the port's
  place (test/catchup.mjs) and the server's half answering as it does
  (co.fwoar.moldable.sync). Run ./build.sh first."
  (:require [clojure.data.json :as json]
            [clojure.test :refer [deftest is testing]]
            [co.fwoar.moldable-native.loop :as loop]
            [co.fwoar.moldable-native.sync-test :as st]
            [co.fwoar.moldable.db :as d]
            [co.fwoar.moldable.merkle :as merkle]
            [co.fwoar.moldable.sync :as sync]
            [co.fwoar.moldable.trace :as trace]))

(defn- traced [f]
  (let [events (atom [])]
    (trace/sink! ::test #(swap! events conj %))
    (try [(f) @events] (finally (trace/sink! ::test nil)))))

(defn- never [& _] (throw (ex-info "nothing is taken here" {})))

(def ^:private version (sync/mark "r1" "m1" "c1"))

(deftest what-the-copy-asks-first
  (let [[out events] (traced #(loop/catch-up nil {"op" "begin" "version" version "holds" false} never))]
    (is (= {"method" "GET" "path" "/api/sync"
            "query" (get (sync/asking version) "query")}
           (get out "ask")))
    (is (= {"phase" "first" "version" version "rounds" 0} (get out "state")))
    (is (= "Hello" (:act (first events)))))
  (testing "a write is queued: the copy waits for the outbox, and nothing is asked"
    (let [[out events] (traced #(loop/catch-up nil {"op" "begin" "version" version "holds" true} never))]
      (is (= {"do" "held"} out))
      (is (= [] events)))))

(deftest what-the-first-answer-ends
  (let [state {"phase" "first" "version" version "rounds" 0}
        said  (fn [answer] (loop/catch-up state (merge {"op" "answer"} answer) never))]
    (is (= {"do" "none"} (said {"status" 404})) "a server with no such route")
    (is (= {"do" "refused" "status" 401 "message" "revoked"} (said {"status" 401 "error" "revoked"})))
    (is (= {"do" "refused" "status" 503 "message" ""} (said {"status" 503})))
    (is (= {"do" "same"} (said {"status" 200 "kind" "same"})))
    (is (= {"do" "whole" "version" "the-mark"} (said {"status" 200 "kind" "whole" "mark" "the-mark"}))
        "the answer's body is the copy: the port keeps it")
    (is (= {"do" "none"} (said {"status" 200 "kind" "something-new"})))
    (testing "a difference or a walk is taken by a core that has the copy"
      (is (= {"state" (assoc state "phase" "taking") "take" true} (said {"status" 200 "kind" "difference"})))
      (is (= {"state" (assoc state "phase" "taking") "take" true} (said {"status" 200 "kind" "walk"}))))
    (testing "the trace says which step each was"
      (is (= ["RecvRefused"] (mapv :act (second (traced #(said {"status" 403}))))))
      (is (= ["RecvWhole"] (mapv :act (second (traced #(said {"status" 200 "kind" "whole" "mark" version}))))))
      (is (= [{:act "RecvSame" :root "r1" :meta "m1" :taken false :more false}]
             (second (traced #(said {"status" 200 "kind" "same"}))))))))

(deftest what-the-copy-has-of-the-devices-own
  (let [begun  (get (loop/catch-up nil {"op" "begin" "version" version "holds" false "settled" ["w1" "w2"]} never) "state")
        said   (fn [state answer] (loop/catch-up state (merge {"op" "answer" "status" 200} answer) never))
        has    (fn [ids] {"op" "refreshed" "ids" ids})
        taking (fn [answer made] (loop/catch-up (get (said begun answer) "state") {"op" "take" "body" "" "version" version}
                                                (fn [_ _] made)))]
    (testing "what was settled as it began is in what a server up to date sends"
      (is (= {"do" "same" "refreshed" (has ["w1" "w2"])} (said begun {"kind" "same"})))
      (is (= {"do" "whole" "version" "m" "refreshed" (has ["w1" "w2"])} (said begun {"kind" "whole" "mark" "m"})))
      (is (= {"do" "adopt" "version" "m" "refreshed" (has ["w1" "w2"])}
             (taking {"kind" "difference"} {"done" {"version" "m"}}))))
    (testing "of a graph not built since the server's last write, nothing is known to be in it: brought along again"
      (is (= {"do" "same" "refreshed" (has []) "again" true} (said begun {"kind" "same" "behind" true})))
      (is (= {"do" "adopt" "version" "m" "refreshed" (has []) "again" true}
             (taking {"kind" "difference" "behind" true} {"done" {"version" "m"}}))))
    (testing "the whole asked for in its place says so for itself"
      (let [whole (get (taking {"kind" "difference" "behind" true} {"whole" "it did not fit"}) "state")]
        (is (= (has ["w1" "w2"]) (get (said whole {"kind" "whole" "mark" "m"}) "refreshed")))))))

(deftest what-taking-an-answer-comes-to
  (let [state {"phase" "taking" "version" version "rounds" 0}
        take  (fn [made] (fn [body v] (is (= "the body" body)) (is (= version v)) made))
        step  (fn [made] (loop/catch-up state {"op" "take" "body" "the body" "version" version} (take made)))]
    (is (= {"do" "adopt" "version" "new"} (step {"done" {"version" "new"}})))
    (is (= {"do" "same"} (step {"same" {"version" version}})))
    (testing "a walk goes on: its next request, to be answered to the core that has the copy"
      (is (= {"state" {"phase" "walk" "version" version "rounds" 1} "walk" true
              "ask" {"method" "POST" "path" "/api/sync-nodes" "body" {"root" "r2" "want" ["a"]}}}
             (step {"ask" {"method" "POST" "path" "/api/sync-nodes" "body" {"root" "r2" "want" ["a"]}}}))))
    (testing "the copy cannot follow: it asks for the whole, saying it holds nothing"
      (let [[out events] (traced #(step {"whole" "the difference is from another copy"}))]
        (is (= {"method" "GET" "path" "/api/sync" "query" {"whole" "1"}} (get out "ask")))
        (is (= "whole" (get-in out ["state" "phase"])))
        (is (= "the difference is from another copy" (get out "why")))
        (is (= [{:act "Hello" :root nil :meta nil}] events))))
    (testing "no copy is kept after all (it was let go of meanwhile): the whole"
      (is (= {"whole" "1"} (get-in (loop/catch-up state {"op" "take" "body" "the body" "version" nil} never) ["ask" "query"]))))))

(deftest a-walk-ends
  (let [walking (fn [rounds] {"phase" "walk" "version" version "rounds" rounds})
        more    (fn [_ _] {"ask" {"method" "POST" "path" "/api/sync-nodes" "body" {}}})]
    (testing "the server let the tree go meanwhile, or refuses: the whole is asked for"
      (let [[out events] (traced #(loop/catch-up (walking 3) {"op" "answer" "status" 409} never))]
        (is (= {"whole" "1"} (get-in out ["ask" "query"])))
        (is (= ["RecvGone" "Hello"] (mapv :act events))))
      (is (= ["RecvRefused" "Hello"]
             (mapv :act (second (traced #(loop/catch-up (walking 3) {"op" "answer" "status" 401} never)))))))
    (testing "it goes on for so many requests and no more"
      (is (= 32 loop/walk-rounds))
      (is (= 32 (get-in (loop/catch-up (walking 31) {"op" "answer" "status" 200 "body" "b"} more) ["state" "rounds"])))
      (let [out (loop/catch-up (walking 32) {"op" "answer" "status" 200 "body" "b"} more)]
        (is (= {"whole" "1"} (get-in out ["ask" "query"])) "the thirty-third is the whole")
        (is (nil? (get out "walk")))))
    (testing "the whole asked for: kept, or the catching up is refused"
      (let [state {"phase" "whole" "version" version}]
        (is (= {"do" "whole" "version" "m"} (loop/catch-up state {"op" "answer" "status" 200 "kind" "whole" "mark" "m"} never)))
        (is (= {"do" "refused" "status" 0 "message" "the server did not send the whole graph"}
               (loop/catch-up state {"op" "answer" "status" 200 "kind" "same"} never)))
        (is (= {"do" "refused" "status" 0 "message" "the server did not send the whole graph"}
               (loop/catch-up state {"op" "answer" "status" 404} never)))
        (is (= {"do" "refused" "status" 403 "message" "no"} (loop/catch-up state {"op" "answer" "status" 403 "error" "no"} never)))))
    (testing "a request that does not come back ends it: the port tries again in its own time"
      (let [[out events] (traced #(loop/catch-up (walking 2) {"op" "failed" "error" "timed out"} never))]
        (is (= {"do" "failed" "error" "timed out"} out))
        (is (= [{:act "Timeout"}] events))))))

;; ------------------------------------------------------- against the core as built

(defn- served [db commit]
  (let [snap {:db db :schema {":object/title" {":graph/doc" "a title"}} :built commit :stats {"n" 1}}
        meta (sync/meta-data snap)]
    (assoc snap :tree (merkle/tree db) :meta meta :meta-hash (sync/meta-hash meta) :commit commit)))

(defn- whole-answer [now]
  {"status" 200 "kind" "whole" "mark" (sync/mark (:root (:tree now)) (:meta-hash now) (:commit now))
   "body" (json/write-str (sync/snapshot-data now))})

(defn- in-the-core
  "The copy `was` caught up with the server at `now` (which kept the trees `earlier`) by
  the core, node in the port's place; `more` is merged into what it is given."
  [was now earlier more]
  (let [version (sync/mark (:root (:tree was)) (:meta-hash was) "c1")
        first   (sync/answer now earlier (let [{:keys [root meta]} (sync/read-mark version)]
                                           {:root root :meta meta :chunking merkle/chunking}))
        inputs  (java.io.File/createTempFile "catchup" ".json")]
    (try
      (spit inputs (json/write-str (merge {"snapshot" (sync/snapshot-data was) "version" version
                                           "first" {"status" 200 "kind" (:sync first) "mark" (:mark first) "body" (:body first)}
                                           "whole" (whole-answer now)
                                           "nodes" (into {} (for [[h n] (:nodes (:tree now))] [h (merkle/node-data n)]))}
                                          more)))
      (let [p   (.start (ProcessBuilder. ["node" "test/catchup.mjs" "resources/co/fwoar/moldable_native/moldable-core.js" (str inputs)]))
            out (slurp (.getInputStream p))
            err (slurp (.getErrorStream p))]
        (when-not (zero? (.waitFor p)) (throw (ex-info (str "node failed: " err) {})))
        (json/read-str out))
      (finally (.delete inputs)))))

(defn- kept-root [out]
  (:root (merkle/tree (d/from-serializable (get (json/read-str (get out "kept")) "db")))))

(def ^:private graph @#'st/graph)
(def ^:private changed @#'st/changed)

(deftest the-core-decides-and-the-port-carries
  (let [was (served (graph 300) "c1")
        now (served (changed (graph 300)) "c2")
        mark (sync/mark (:root (:tree now)) (:meta-hash now) "c2")]
    (testing "by the fast path: one request, and the copy is the server's"
      (let [out (in-the-core was now [(:tree was)] {})]
        (is (= {"do" "adopt" "version" mark} (get out "did")))
        (is (= 1 (count (get out "asked"))))
        (is (= (:root (:tree now)) (kept-root out)))
        (is (= ["Hello" "RecvDiff"] (mapv #(get % "act") (get out "events"))))))
    (testing "by a walk: its rounds asked for by the core"
      (let [out (in-the-core was now [] {})]
        (is (= {"do" "adopt" "version" mark} (get out "did")))
        (is (<= 1 (get out "rounds") 5))
        (is (= (inc (get out "rounds")) (count (get out "asked"))))
        (is (every? #(= "/api/sync-nodes" (get % "path")) (rest (get out "asked"))))
        (is (= (:root (:tree now)) (kept-root out)))
        (is (= "RecvWalk" (get-in out ["events" 1 "act"])))
        (is (= "RecvNodes" (get (last (get out "events")) "act")))))
    (testing "the server lets the tree go in the middle of a walk: the whole, asked for and kept"
      (let [out (in-the-core was now [] {"gone" 1})]
        (is (= {"do" "whole" "version" mark} (get out "did")))
        (is (= {"method" "GET" "path" "/api/sync" "query" {"whole" "1"}} (last (get out "asked"))))
        (is (= (:root (:tree now)) (kept-root out)))
        (is (= ["Hello" "RecvWalk" "RecvGone" "Hello" "RecvWhole"] (mapv #(get % "act") (get out "events"))))))
    (testing "a write is queued: nothing is asked"
      (let [out (in-the-core was now [] {"holds" true})]
        (is (= {"do" "held"} (get out "did")))
        (is (= [] (get out "asked")))
        (is (= [] (get out "events")))))
    (testing "a request that never comes back ends it, and the copy is as it was"
      (let [out (in-the-core was now [] {"fails" 2})]
        (is (= "failed" (get-in out ["did" "do"])))
        (is (nil? (get out "kept")))
        (is (= "Timeout" (get (last (get out "events")) "act")))))
    (testing "a walk whose round never came back, and the next attempt over the same core: begun anew, and it ends"
      (let [out (in-the-core was now [] {"fails" 2 "again" true})]
        (is (= {"do" "adopt" "version" mark} (get out "did")))
        (is (= (:root (:tree now)) (kept-root out)))
        (is (not-any? #(get-in % ["query" "whole"]) (get out "asked")) "by its walk, not by the whole")))
    (testing "no copy is kept: the first answer is the whole"
      (let [out (in-the-core was now [] {"snapshot" nil "version" nil "first" (whole-answer now)})]
        (is (= {"do" "whole" "version" mark} (get out "did")))
        (is (= {"chunking" merkle/chunking} (get-in out ["asked" 0 "query"])))
        (is (= (:root (:tree now)) (kept-root out)))))))

(ns co.fwoar.moldable-native.sync-test
  "The core brings a copy up to date by difference as the server's half answers it
  (co.fwoar.moldable.sync): the copy the bundle keeps afterwards holds the server's facts,
  by the fast path and by a walk. The bundle is evaluated by node as one plain script, as
  JavaScriptCore evaluates it (test/sync.mjs); run ./build.sh first."
  (:require [clojure.data.json :as json]
            [clojure.java.shell :as sh]
            [clojure.test :refer [deftest is testing]]
            [co.fwoar.moldable.db :as d]
            [co.fwoar.moldable.merkle :as merkle]
            [co.fwoar.moldable.sync :as sync]))

(def ^:private schema
  {:object/id    {:db/unique :db.unique/identity}
   :object/links {:db/valueType :db.type/ref :db/cardinality :db.cardinality/many}})

(defn- graph [n]
  (-> (d/empty-db schema)
      (d/db-with (vec (for [i (range n)] {:object/id (str "o" i) :object/title (str "Object " i)
                                          :object/kind (if (even? i) :kind/even :kind/odd) :object/n i})))
      (d/db-with (vec (for [i (range n)] [:db/add [:object/id (str "o" i)] :object/links [:object/id (str "o" (mod (* 7 i) n))]])))))

(defn- changed [db]
  (-> (d/db-with db [[:db/add [:object/id "o5"] :object/title "Five"]
                     [:db.fn/retractEntity [:object/id "o9"]]
                     {:object/id "o-new" :object/title "New" :object/links [[:object/id "o1"]]}])
      (as-> db (d/from-datoms (d/datoms db :eavt) (assoc schema :object/tag {:db/cardinality :db.cardinality/many})))
      (d/db-with [[:db/add [:object/id "o2"] :object/tag "a"] [:db/add [:object/id "o2"] :object/tag "b"]])))

(defn- served [db commit]
  (let [snap {:db db :schema {":object/title" {":graph/doc" "a title"}} :built commit :stats {"n" 1}}
        meta (sync/meta-data snap)]
    (assoc snap :tree (merkle/tree db) :meta meta :meta-hash (sync/meta-hash meta) :commit commit)))

(defn- in-the-core
  "The bundle given a copy of `was` and the server's first answer to it from `now` —
  with `abandon`, the attempt given up on after that many rounds of its walk and begun
  again over the same core."
  [was now earlier & [abandon]]
  (let [version (sync/mark (:root (:tree was)) (:meta-hash was) "c1")
        first   (sync/answer now earlier (let [{:keys [root meta]} (sync/read-mark version)]
                                           {:root root :meta meta :chunking merkle/chunking}))
        inputs  (java.io.File/createTempFile "sync" ".json")]
    (spit inputs (json/write-str {"snapshot" (sync/snapshot-data was) "version" version
                                  "first" (json/read-str (:body first))
                                  "abandon" abandon
                                  "nodes" (into {} (for [[h n] (:nodes (:tree now))] [h (merkle/node-data n)]))}))
    (let [{:keys [exit out err]} (sh/sh "node" "test/sync.mjs" "resources/co/fwoar/moldable_native/moldable-core.js" (str inputs))]
      (.delete inputs)
      (is (zero? exit) err)
      (assoc (json/read-str out) "kind" (:sync first)))))

(defn- kept-root [out]
  (:root (merkle/tree (d/from-serializable (get (json/read-str (get out "snapshot")) "db")))))

(deftest the-core-brings-its-copy-to-the-servers
  (let [was (served (graph 300) "c1")
        now (served (changed (graph 300)) "c2")]
    (testing "by the fast path"
      (let [out (in-the-core was now [(:tree was)])]
        (is (= "difference" (get out "kind")))
        (is (= {"version" (sync/mark (:root (:tree now)) (:meta-hash now) "c2")} (get-in out ["said" "done"])))
        (is (= (:root (:tree now)) (kept-root out)) "the copy kept holds the server's facts")
        (is (= {"n" 1} (get (json/read-str (get out "snapshot")) "stats")))))
    (testing "by a walk"
      (let [out (in-the-core was now [])]
        (is (= "walk" (get out "kind")))
        (is (<= 1 (get out "rounds") 5))
        (is (= (:root (:tree now)) (kept-root out)))))
    (testing "a walk given up on is not gone on with: the next attempt's first answer begins anew, the copy not loaded again"
      (doseq [after [0 1]]
        (let [out (in-the-core was now [] after)]
          (is (= {"version" (sync/mark (:root (:tree now)) (:meta-hash now) "c2")} (get-in out ["said" "done"])) (str "after " after))
          (is (= (:root (:tree now)) (kept-root out))))))
    (testing "what it asks first"
      (is (= {"path" "/api/sync" "query" {"chunking" merkle/chunking "root" (:root (:tree was)) "meta" (:meta-hash was) "commit" "c1"}}
             (get (in-the-core was now []) "ask"))))))

(defn recorded
  "What the Swift tests catch a copy up from (Fixtures/sync.json): the copy and its
  version, the server's answers to it by the fast path and by a walk (each with the mark
  it says), every node of the server's tree, and the root the copy must come to."
  []
  (let [was (served (graph 300) "c1")
        now (served (changed (graph 300)) "c2")
        version (sync/mark (:root (:tree was)) (:meta-hash was) "c1")
        asked {:root (:root (:tree was)) :meta (:meta-hash was) :chunking merkle/chunking}]
    {"copy"       (json/write-str (sync/snapshot-data was))
     "version"    version
     "difference" (:body (sync/answer now [(:tree was)] asked))
     "walk"       (:body (sync/answer now [] asked))
     "mark"       (sync/mark (:root (:tree now)) (:meta-hash now) "c2")
     "nodes"      (into (sorted-map) (for [[h n] (:nodes (:tree now))] [h (merkle/node-data n)]))
     "root"       (:root (:tree now))}))

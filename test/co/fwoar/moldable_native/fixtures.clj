(ns co.fwoar.moldable-native.fixtures
  "The Swift package's test data, from the conformance test's documents:
  swift/Tests/MoldableKitTests/Fixtures/inputs.json (what the core is given) and
  trees.json (each document's pane tree as the server makes it). The Swift tests
  run the core in JavaScriptCore over the inputs and require the trees, and draw
  the trees with the SwiftUI port. sync.json is a copy and the server's answers that
  bring it up to date by difference. designer.json is what a designer asked of a server
  and was answered (designer-test/recorded).

    clojure -M:dev:test -m co.fwoar.moldable-native.fixtures    write them again

  The test here fails while they are not what the server makes now."
  (:require [clojure.data.json :as json]
            [clojure.java.io :as io]
            [clojure.test :refer [deftest is]]
            [co.fwoar.moldable.graph :as g]
            [co.fwoar.moldable.objects :as objects]
            [co.fwoar.moldable-native.conformance-test :as conformance]
            [co.fwoar.moldable-native.designer-test :as designer]
            [co.fwoar.moldable-native.sync-test :as sync-test]))

(def ^:private dir "swift/Tests/MoldableKitTests/Fixtures")

(defn- files []
  (g/adapt! objects/adapter)
  (let [docs (conformance/all-documents)]
    {"inputs.json" (conformance/inputs docs)
     "trees.json"  (conformance/trees docs)
     ;; a copy caught up by difference (co.fwoar.moldable.sync)
     "sync.json"   (sync-test/recorded)
     ;; (last: its server is an application of its own, which adapts the graph its way)
     "designer.json" (designer/recorded)}))

(defn- text [x] (str (json/write-str x :escape-unicode false :escape-slash false) "\n"))

(defn -main [& _]
  (doseq [[n x] (files)]
    (io/make-parents (io/file dir n))
    (spit (io/file dir n) (text x))
    (println "wrote" (str dir "/" n)))
  (shutdown-agents))

(deftest the-swift-fixtures-are-current
  (doseq [[n x] (files)]
    (let [f (io/file dir n)]
      (is (.isFile f) (str dir "/" n " is written (clojure -M:dev:test -m co.fwoar.moldable-native.fixtures)"))
      (when (.isFile f)
        (is (= (json/read-str (text x)) (json/read-str (slurp f)))
            (str dir "/" n " is stale: write it again (clojure -M:dev:test -m co.fwoar.moldable-native.fixtures)"))))))

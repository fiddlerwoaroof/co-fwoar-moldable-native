(ns co.fwoar.moldable-native.loop-test
  "The command loop a port drives, over the command table a real pane tree
  carries (the conformance test's own document): a gesture finds the translator
  the browser would fire, and running a command changes the state as the
  browser's loop does."
  (:require [clojure.test :refer [deftest is testing]]
            [co.fwoar.moldable.graph :as g]
            [co.fwoar.moldable.objects :as objects]
            [co.fwoar.moldable-native.conformance-test :as conformance]
            [co.fwoar.moldable-native.loop :as loop]))

(defn- table []
  (get (#'conformance/on-the-jvm {"source" @#'conformance/own-document "state" {}}) "table"))

(def ^:private grace {"eid" 4 "type" "person" "title" "Grace Hopper" "object" "grace" "ns" "person"})
(def ^:private london {"eid" 5 "type" "place" "title" "London" "object" "london" "ns" "place"})
(def ^:private year {"object" "1906" "type" "year" "value" true "text" 1906})

(deftest a-gesture-runs-what-the-browser-runs
  (g/adapt! objects/adapter)
  (let [t (table)]
    (testing "the document's own translator beats the global table's for its type"
      (is (= ["pick" "object"] (get (loop/gesture t {} grace "select") "command"))))
    (testing "another type falls back to the global translator for any entity"
      (is (= ["open" "object"] (get (loop/gesture t {} london "select") "command"))))
    (testing "a plain value is not an entity: nothing applies to it"
      (is (nil? (loop/gesture t {} year "select"))))
    (testing "the menu: one entry per command, best first, with the gesture that also runs it"
      (let [m (loop/menu t {} grace)]
        (is (= "pick" (first (get (first m) "command"))))
        (is (= "click" (get (first m) "gesture")))
        (is (= (count m) (count (distinct (map #(first (get % "command")) m)))))))
    (testing "the port's words for its gestures: in the menu and the pointer's line"
      (let [touch {"select" "tap" "menu" "long press"}]
        (is (= "tap" (get (first (loop/menu t {} grace nil touch)) "gesture")))
        (is (= "person  ·  tap: Show whom they know  ·  long press: menu"
               (loop/pointer-doc t {} grace nil touch)))
        (is (re-find #"^person  ·  click: " (loop/pointer-doc t {} grace nil nil)) "the browser's, given none")
        (is (nil? (loop/pointer-doc t {} year nil touch)) "nothing applies: not sensitive")))
    (testing "while an argument is accepted, a presentation of the wanted type answers it"
      (is (= {"command" nil "translator" -1 "doc" "Choose this"
              "result" grace}
             (select-keys (loop/gesture t {} grace "select" "person") ["command" "translator" "doc" "result"])))
      (is (nil? (loop/gesture t {} london "select" "person")) "another type does not")
      (is (re-find #"point at a person" (loop/accept-prompt "Show whom they know: who" "person"))))))

(deftest running-a-command-changes-the-state-as-the-browser-does
  (g/adapt! objects/adapter)
  (let [t (table)]
    (testing "a translator's command, given the presentation it fired on"
      (is (= {"state" {"who" "grace"} "changed" true "effects" []}
             (loop/run t ["pick" "object"] {"object" grace} {"who" "ada"}))))
    (testing "a gadget's: a value typed keeps its mark; clearing empties the slot"
      (is (= {"word" "=lace"} (get (loop/run t ["set-slot" "word" "=lace"] {} {}) "state")))
      (is (= {"who" nil} (get (loop/run t ["clear-slot" "who"] {} {"who" "ada"}) "state")))
      (is (false? (get (loop/run t ["clear-slot" "who"] {} {"who" nil}) "changed"))))
    (testing "effects that are not the state's are handed to the host, bound"
      (is (= {"state" {} "changed" false "effects" [["navigate" london]]}
             (loop/run t ["open" "object"] {"object" london} {})))
      (is (= [["show-ui" "browse"]] (get (loop/run t ["show-ui" "browse"] {} {}) "effects"))))
    (testing "a missing argument is asked for, not guessed"
      (is (= {"wanting" {"arg" "value" "type" "any" "index" 1 "doc" "Put a value in a slot"}}
             (loop/run t ["set-slot" "word"] {} {})))
      (is (= {"arg" "who" "type" "person" "index" 0 "doc" "Show whom they know"}
             (get (loop/run t ["pick"] {} {}) "wanting"))))
    (testing "an unknown command"
      (is (= {"unknown" "nope"} (loop/run t ["nope"] {} {}))))))

(deftest an-address-runs-what-its-route-says
  (let [table  {"commands" {"show-page" {"args" [["page" "any"]]}
                            "show-ui"   {"args" [["name" "any"]]}
                            "show-home" {"args" []}}}
        rows   [["/" "show-home"] ["/ui" "show-ui" {:name ""}] ["/ui/{name*}" "show-ui"] ["/{page*}" "show-page"]]]
    (is (= ["show-home"] (loop/address table rows "/")))
    (is (= ["show-ui" "browse"] (loop/address table rows "/ui/browse/")) "a slash ending it is not read")
    (is (= ["show-ui" ""] (loop/address table rows "/ui")) "what a row fixes is given")
    (is (= ["show-page" "wp:Alan_Turing"] (loop/address table rows "/wp:Alan_Turing")))
    (is (= ["show-page" "source:a/b.txt"] (loop/address table rows "/source:a/b.txt")))
    (is (nil? (loop/address table [["/ui/{name}" "show-ui"]] "/elsewhere")))))

(deftest a-command-run-is-shown-at-its-address
  (let [table {"commands" {"show-page" {"args" [["page" "any"]]}
                           "show-ui"   {"args" [["name" "any"]]}
                           "show-home" {"args" []}
                           "inspect"   {"args" [["object" "entity"]]}}}
        rows  [["/" "show-home"] ["/ui" "show-ui" {:name ""}] ["/ui/{name*}" "show-ui"]
               ["/ann:{id}" "show-annotation" {:history "replace"}] ["/{page*}" "show-page"]]]
    (is (= {"path" "/" "history" nil} (loop/executed table rows ["show-home"] {})))
    (is (= {"path" "/ui" "history" nil} (loop/executed table rows ["show-ui" ""] {})) "a row's fixed arguments")
    (is (= {"path" "/ui/browse" "history" nil} (loop/executed table rows ["show-ui" "browse"] {})))
    (is (= {"path" "/wp:Alan_Turing" "history" nil} (loop/executed table rows ["show-page" "wp:Alan_Turing"] {}))
        "a namespace's colon is left as it is")
    (is (= {"path" "/example-concept" "history" nil}
           (loop/executed table rows ["show-page" "object"] {"object" {"object" "example-concept" "type" "concept"}}))
        "an argument given by a gesture: its object")
    (is (nil? (loop/executed table rows ["inspect" "x"] {})) "no route is for it")
    (is (nil? (loop/executed table rows ["show-page"] {})) "an argument missing")))

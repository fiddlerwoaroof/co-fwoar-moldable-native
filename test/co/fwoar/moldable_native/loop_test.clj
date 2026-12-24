(ns co.fwoar.moldable-native.loop-test
  "The command loop a port drives, over the command table a real pane tree
  carries (the conformance test's own document): a gesture finds the translator
  the browser would fire, and running a command changes the state as the
  browser's loop does."
  (:require [clojure.test :refer [deftest is testing]]
            [co.fwoar.moldable.db :as d]
            [co.fwoar.moldable.graph :as g]
            [co.fwoar.moldable.objects :as objects]
            [co.fwoar.moldable.progress :as progress]
            [co.fwoar.moldable.routes :as routes]
            [co.fwoar.moldable-native.conformance-test :as conformance]
            [co.fwoar.moldable-native.loop :as loop]
            [co.fwoar.moldable.ui :as ui]
            [clojure.data.json :as json]))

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
    (testing "a drop: what the :drop translator for the two runs, where one says a drop is taken"
      (let [t (update t "translators" conj {"id" 99 "from" "person" "onto" "place" "to" "command" "gesture" "drop"
                                            "priority" 0 "command" ["visit" "object" "target"] "doc" "Visit"})]
        (is (= {"command" ["visit" "object" "target"] "translator" 99 "doc" "Visit"} (loop/drop-hit t {} grace london)))
        (is (nil? (loop/drop-hit t {} london grace)) "a place dropped on a person: nothing takes it")
        (is (loop/drop-target? t london))
        (is (not (loop/drop-target? t grace)))))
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
    (testing "all of it at once, as a port asks before it shows a tree"
      (doseq [p [grace london year] context [nil "person"] labels [nil {"select" "tap" "menu" "long press"}]]
        (is (= (into {} (remove (comp #(or (nil? %) (false? %) (= [] %)) val))
                     {"select"   (loop/gesture t {} p "select" context)
                      "describe" (loop/gesture t {} p "describe" context)
                      "menu"     (loop/menu t {} p context labels)
                      "line"     (loop/pointer-doc t {} p context labels)
                      "drops"    (loop/drop-target? t p)})
               (loop/answers t {} p context labels))))
      (is (= {} (loop/answers t {} year nil nil)) "nothing said of what is not sensitive")
      (testing "of many at once, each as it is answered alone: what is said of one object is said of no other of its kind"
        (let [about  (-> t
                         (assoc-in ["commands" "only-her"] {"args" [["who" "person"]] "about" "who" "tested" true "doc" "Only her"})
                         (update "translators" conj
                                 {"id" 900 "from" "person" "to" "command" "gesture" "menu" "command" ["only-her" "object"] "doc" "Only her"}
                                 {"id" 901 "from" "person" "to" "command" "gesture" "menu" "command" ["greet" "object"] "doc" "Tested" "tested" true}))
              tested {"commands" {"only-her" {"grace" true}} "901" {"ada" true}}
              ada    {"object" "ada" "type" "person"}
              many   [grace ada london year grace (assoc ada "views" ["v"]) {"object" "edith" "type" "person"}]]
          (is (= (map #(loop/answers about tested % nil nil) many) (loop/all-answers about tested many nil nil)))
          (is (= (map #(loop/answers about tested % "person" nil) many) (loop/all-answers about tested many "person" nil)))
          (is (apply distinct? (map #(get (loop/answers about tested % nil nil) "menu") [grace ada {"object" "edith" "type" "person"}]))))))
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
    (testing "a gadget's: a value typed is tagged or marked; clearing empties the slot"
      (is (= {"word" "=lace"} (get (loop/run t ["set-slot" "word" {"value" "lace"}] {} {}) "state")))
      (is (= {"word" "==lace"} (get (loop/run t ["set-slot" "word" {"value" "=lace"}] {} {}) "state"))
          "a value beginning with '=' keeps its leading '=' once stored in a slot")
      (is (= {"word" nil} (get (loop/run t ["set-slot" "word" {"value" ""}] {} {"word" "=lace"}) "state"))
          "an empty tagged value clears the slot rather than storing '='")
      (is (= {"word" "=1906"} (get (loop/run t ["set-slot" "word" year] {} {}) "state"))
          "a value presentation passed inline binds its object, not its boolean value marker")
      (is (= {"who" "grace"} (get (loop/run t ["set-slot" "who" "grace"] {} {}) "state"))
          "an entity ref chosen for a slot stays an object ref")
      (is (= {"who" nil} (get (loop/run t ["clear-slot" "who"] {} {"who" "ada"}) "state")))
      (is (false? (get (loop/run t ["clear-slot" "who"] {} {"who" nil}) "changed"))))
    (testing "effects that are not the state's are handed to the host, tagged"
      (is (= {"state" {} "changed" false "effects" [["navigate" london]]}
             (loop/run t ["open" "object"] {"object" london} {})))
      (is (= [["show-ui" {"value" "browse"}]] (get (loop/run t ["show-ui" "browse"] {} {}) "effects")))
      (is (= [["show-ui" {"value" "=draft"}]] (get (loop/run t ["show-ui" {"value" "=draft"}] {} {}) "effects"))
          "a tagged plain value beginning with '=' reaches the host intact")
      ;; ticket:fccecb5d: the address of no UI in particular shows the document
      ;; that lists them, as the browser's client/list-document
      (is (= [["show-ui" {"value" "uis"}]] (get (loop/run t ["show-ui" ""] {} {}) "effects"))
          "a show-ui that names none shows the list of them")
      (is (= "uis" (loop/document ["show-ui" ""])))
      (is (= "uis" (loop/document ["show-ui" {"value" ""}])))
      (is (= "browse" (loop/document ["show-ui" "browse"])))
      (is (= "browse" (loop/document ["show-ui" {"value" "browse"}])))
      (is (nil? (loop/document ["show-page" "x"])))
      (is (= [["inspect" {"type" "entity" "object" "grace"}]]
             (get (loop/run t ["inspect" "grace"] {} {}) "effects")))
      ;; ticket:27b7c3fc: the designer's address is the core's to say, on a view there
      ;; is and on a new one of a type (which begins with its prompt)
      (is (= [["design" {"value" "wine-card"} {"value" "source:A b/c.txt"}
               {"value" "/ui/view:wine-card?design=1&object=source:A%20b%2Fc.txt"}]]
             (get (loop/run t ["design-view" "=wine-card" "=source:A b/c.txt"] {} {}) "effects")))
      (is (= {"value" "/ui/view:person-view?design=1&object=%3DGrace&presents=person&first=prompt"}
             (last (first (get (loop/run t ["new-view" "=person-view" "==Grace" "=person"] {} {}) "effects"))))
          "a plain value in hand keeps its mark")
      (is (= "new-view" (get-in (loop/run (assoc t "ops" ["read"]) ["new-view" "=v" "=ada" "=person"] {} {}) ["disabled" "command"]))
          "not for a session that may not design"))
    (testing "a missing argument is asked for, not guessed: a value in a sheet of all of
              them, holding what the command has; an object pointed at"
      (is (= {"asking" {"command" "set-slot" "doc" "Put a value in a slot"
                        "args" [{"arg" "slot" "type" "state-slot" "value" "word"} {"arg" "value" "type" "any"}]}}
             (loop/run t ["set-slot" "word"] {} {})))
      (is (= "lace" (get-in (loop/run t ["note" {"value" "lace"}] {} {}) ["asking" "args" 0 "value"])))
      (is (= "=lace" (get-in (loop/run t ["note" {"value" "=lace"}] {} {}) ["asking" "args" 0 "value"])))
      (is (= {"arg" "who" "type" "person" "index" 0 "doc" "Show whom they know"
              "naming" {"command" "" "doc" "Show whom they know: who" "args" [{"arg" "who" "type" "person"}]}}
             (get (loop/run t ["pick"] {} {}) "wanting"))))
    (testing "an object wanted is named instead of pointed at: a sheet of its one field, whose
              answer is the object, given as one pointed at is"
      (let [naming (get-in (loop/run t ["pick"] {} {}) ["wanting" "naming"])
            object (loop/named naming {"who" " grace "})]
        (is (= {"object" "grace" "type" "person"} object))
        (is (nil? (loop/named naming {"who" "  "})) "left empty: still to be pointed at")
        (is (nil? (loop/named naming {})))
        (is (= {"state" {"who" "grace"} "changed" true "effects" []}
               (loop/run t (loop/give ["pick"] 0 object) {} {"who" "ada"})))
        (is (= {"state" {"who" "object"} "changed" true "effects" []}
               (loop/run t (loop/give ["pick"] 0 (loop/named naming {"who" "object"})) {"object" grace} {"who" "ada"}))
            "an object whose ref is a name of what the command was given is still that object")))
    (testing "what the sheet gave is the command again: a value tagged, asked once"
      (let [again (loop/accepted t ["set-slot" "word"] {"slot" "word" "value" "lace"})]
        (is (= ["set-slot" "word" {"value" "lace"}] again) "a slot named is not a value: it is kept as typed")
        (is (= {"word" "=lace"} (get (loop/run t again {loop/accepted-key true} {"word" nil}) "state"))))
      (is (= ["note" {"value" ""} {"value" ""}] (loop/accepted t ["note"] {}))
          "what the sheet left empty is the empty value"))
    (testing "a set keeps what it is given, the empty text included: only clear empties a slot"
      (let [t (assoc-in t ["commands" "choose"] {"args" [["path" "any"]] "do" [["set" "chosen" "path"] ["set" "pane" "node"] ["set" "open" false]]})]
        (is (= {"chosen" "" "pane" "node" "open" false} (get (loop/run t ["choose" ""] {} {"chosen" "0,1"}) "state")))
        (is (= {"chosen" "0,1" "pane" "node" "open" false} (get (loop/run t ["choose" "0,1"] {} {}) "state")))))
    (testing "an object the sheet left empty keeps what the command had, else is pointed at"
      (let [t (assoc-in t ["commands" "meet"] {"args" [["who" "person"] ["word" "any"]] "do" [["set" "who" "who"]]})]
        (is (= ["meet" "grace" {"value" "hi"}] (loop/accepted t ["meet" "grace"] {"who" " " "word" "hi"})))
        (is (= ["meet" "london" {"value" "hi"}] (loop/accepted t ["meet" "grace"] {"who" " london " "word" "hi"})))
        (is (= "who" (get-in (loop/run t ["meet" nil {"value" "hi"}] {loop/accepted-key true} {}) ["wanting" "arg"])))))
    (testing "a command that says what to confirm asks it, of what it was given, before anything"
      (is (= {"confirming" {"question" "Forget whom they know?" "doc" "Forget who" "values" []}}
             (loop/run t ["forget"] {} {"who" "ada"})))
      (is (= {"who" nil} (get (loop/run t ["forget"] {loop/confirmed-key true} {"who" "ada"}) "state"))))
    (testing "an unknown command"
      (is (= {"unknown" "nope"} (loop/run t ["nope"] {} {}))))))

(deftest the-palette-and-the-history-of-presentations
  (g/adapt! objects/adapter)
  (let [t (table)]
    (testing "the palette lists what the browser's lists: the commands offered by name, narrowed by what is typed"
      (let [all (loop/palette t "" false)]
        (is (some #(= "pick" (get % "command")) all))
        (is (some #(= "show-home" (get % "command")) all))
        (is (not-any? #(#{"sheet-accept" "set-slot" "command-palette" "palette-run"} (get % "command")) all))
        (is (= ["pick"] (map #(get % "command") (loop/palette t "whom they know" false))))
        (is (= "⇧⌘H" (get (first (loop/palette t "show-home" true)) "key")))
        (is (= "Ctrl+Shift+H" (get (first (loop/palette t "show-home" false)) "key")))))
    (testing "what a searchable picker lists is what the store answers a completing field with (ticket:c425d2f6)"
      (let [options (vec (for [i (range 70)] {"value" (str "p" i) "text" (if (= i 66) "Grace" (str "Person " i))}))]
        (is (= {"total" 70 "count" 50} (let [{:strs [options total]} (loop/completions options "" nil)] {"total" total "count" (count options)})))
        (is (= {"options" [{"value" "p66" "text" "Grace"}] "total" 1} (loop/completions options "grace" nil)))
        (is (= ["p6" "p60" "p61"] (map #(get % "value") (get (loop/completions options "p6" 3) "options"))))
        (is (= 11 (get (loop/completions options "p6" 3) "total")))))
    (testing "the arrow keys' step through its list is the interaction model's (ticket:c033c876)"
      (is (= [0 1 0 2 nil] [(loop/palette-step 3 nil 1) (loop/palette-step 3 0 1) (loop/palette-step 3 2 1)
                            (loop/palette-step 3 nil -1) (loop/palette-step 0 nil 1)]))
      (is (some #(= "command-palette" (first %)) (loop/toolbar t))
          "bound to two chords, it still takes its place in a bar"))
    (testing "given the port's answers, a command that is not enabled is not offered by name"
      (let [t'    (-> t (assoc "ops" ["read"])
                      (assoc-in ["commands" "pick" "tested"] true)
                      (assoc-in ["commands" "show-home" "ops"] ["edit"]))
            names (fn [tested] (set (map #(get % "command") (loop/palette t' "" false tested))))]
        (is (not (contains? (names {}) "pick")) "its :when is not answered yet")
        (is (contains? (names {"commands" {"pick" true}}) "pick"))
        (is (not (contains? (names {"commands" {"pick" false}}) "pick")))
        (is (not (contains? (names {"commands" {"pick" true}}) "show-home")) "an operation the session lacks")
        (is (contains? (set (map #(get % "command") (loop/palette t' "" false))) "pick") "no answers given: the whole list")))
    (testing "a command the session was not given the operations for says why; one that only does not apply now does not"
      (let [t'  (-> t (assoc "ops" ["read"]) (assoc-in ["commands" "pick" "tested"] true))
            why (loop/withheld t')]
        (is (some #{"design-shown"} (loop/disabled t' {})))
        (is (= ["Go" "Design This View"] (map #(get-in t ["commands" "design-shown" %]) ["menu" "label"])) "listed in a menu all the same")
        (is (= "Not allowed here: it needs “design”, which this connection was not given." (get why "design-shown")))
        (is (re-find #"“design” and “ask”" (get why "ask-for-ui")))
        (is (not-any? why ["pick" "show-home"]))
        (is (= {} (loop/withheld t)) "a table that names no operations forbids none")
        (is (= [["design-shown"]] (get (loop/run (assoc t "ops" ["design"]) ["design-shown"] {} {}) "effects")))))
    (testing "the command of the palette is in the table, and leaves its effect to the port"
      (is (= {"state" {} "changed" false "effects" [["palette"]]} (loop/run t ["command-palette"] {} {}))))
    (testing "what a command was pointed at with joins the history, the newest first"
      (let [h (-> [] (loop/pointed ["open" "object"] {"object" london}) (loop/pointed ["pick" "object"] {"object" grace}))]
        (is (= [grace london] h))
        (is (= [london grace] (loop/pointed h ["open" "object"] {"object" london})) "pointed at again: it moves up, once")
        (is (= h (loop/pointed h ["pick"] {})) "a command that names nothing pointed at adds nothing")
        (is (= h (loop/pointed h ["show-ui" {"value" "x"}] {})))
        (is (= [{"object" "ada" "type" "person"} grace london] (loop/pointed h ["pick" {"object" "ada" "type" "person"}] {}))
            "an object named in a sheet is given as itself")
        (testing "an object a command lacks is offered the last of them that fits its type"
          (is (= grace (get-in (loop/run t ["pick"] {loop/history-key h} {}) ["wanting" "default"])))
          (is (= london (get-in (loop/run t ["open"] {loop/history-key (loop/pointed h ["open" "object"] {"object" london})} {})
                                ["wanting" "default"]))
              "any entity fits an entity: the newest")
          (is (nil? (get-in (loop/run t ["pick"] {loop/history-key [london]} {}) ["wanting" "default"]))
              "a place is no person")
          (is (not (contains? (get (loop/run t ["pick"] {} {}) "wanting") "default")) "no history: none")
          (is (= {"who" "grace"} (get (loop/run t ["pick" "default"] {"default" grace loop/history-key h} {}) "state"))
              "taken, it is given as one pointed at is"))))))

(deftest a-value-that-says-its-kind-is-asked-for-through-the-view-that-edits-it
  (g/adapt! objects/adapter)
  (let [snap  {:db @#'conformance/db :schema @#'conformance/schema}
        lib   (assoc (#'conformance/library)
                     :prose-editor {:doc "prose, in a box of several lines" :edits "prose" :title "Prose"
                                    :props {:value {:type :string}}
                                    :value :edited
                                    :sources {:edited {:from :box :relation :value}}
                                    :layout [:field {:as :box :lines 4 :value [:prop :value]}]})
        t     {"commands" {"jot" {"doc" "Jot it" "args" [["title" "any"] ["text" "any" "prose"]] "sheet" true
                                  "do" [["set" "word" "text"]]}}}
        asking (get (loop/run t ["jot" {"value" "a title"} {"value" "as it was"}] {} {}) "asking")
        ;; what a port sends for the sheet, from what the loop said it lacks
        ;; (MoldableCore's Core.specs(of:))
        specs (vec (for [{:strs [arg type is]} (get asking "args")] (cond-> [arg type] is (conj is))))
        view  (-> (ui/accept-panes snap lib "jot" {"title" {"value" "a title"} "text" {"value" "as it was"}}
                                   {:specs specs :doc (get asking "doc")})
                  json/write-str json/read-str)
        sheet (loop/prepare-sheet asking view)]
    (is (= [{"arg" "title" "type" "any" "value" "a title"} {"arg" "text" "type" "any" "value" "as it was" "is" "prose"}]
           (get asking "args"))
        "the loop says the kind with what it lacks")
    (is (= [["title" "any"] ["text" "any" "prose"]] specs))
    (is (= {"title" "arg-0/value" "text" "arg-1/value"} (get sheet "reads")))
    (is (= {"arg-0/value" "a title" "arg-1/value" "as it was"} (get sheet "live"))
        "the view's gadget holds the value, under the argument's own name")
    (is (= ["text-field" "text-area"]
           (->> (tree-seq coll? seq (get view "root")) (filter map?) (keep #(get % "gadget")) (map #(get % "class")))))
    (is (= ["jot" {"value" "a title"} {"value" "rewritten"}]
           (loop/accepted t ["jot" {"value" "a title"} {"value" "as it was"}] {"title" "a title" "text" "rewritten"})))
    (is (= {"word" "=rewritten"}
           (get (loop/run t ["jot" {"value" "a title"} {"value" "rewritten"}] {loop/accepted-key true} {}) "state")))))

(deftest a-value-of-an-attribute-is-asked-for-by-what-the-attribute-holds
  (g/adapt! objects/adapter)
  (let [db    (d/db-with (d/empty-db {:object/id   {:db/unique :db.unique/identity}
                                      :attr/ident  {:db/unique :db.unique/identity}
                                      :attr/values {:db/cardinality :db.cardinality/many}})
                         [{:object/id "ada" :person/rank "junior"}
                          {:attr/ident :person/rank :attr/kind "value" :attr/values ["junior" "senior"]}])
        snap  {:db db :schema {}}
        ;; the framework's own table: `change`, whose new value is one of the attribute named
        t     (-> (ui/table {:ui/title "t" :ui/layout [:stack]} db {}) json/write-str json/read-str)
        cmd   ["change" {"value" "ada"} {"value" ":person/rank"} {"value" "junior"}]
        asking (get (loop/run t cmd {} {}) "asking")
        specs (vec (for [{:strs [arg type is]} (get asking "args")] (cond-> [arg type] is (conj is))))
        view  (-> (ui/accept-panes snap {} "change" {"object" {"value" "ada"} "attribute" {"value" ":person/rank"}
                                                     "from" {"value" "junior"}}
                                   {:specs specs :doc (get asking "doc")})
                  json/write-str json/read-str)
        sheet (loop/prepare-sheet asking view)
        menu  (->> (tree-seq coll? seq (get view "root")) (filter map?) (keep #(get % "gadget"))
                   (filter #(= "arg-3/value" (get % "live"))) first)]
    (is (= {"arg" "to" "type" "any" "is" {"of" "attribute" "on" "object"}} (last (get asking "args")))
        "the loop says whose value it is with what it lacks")
    (is (= ["to" "any" {"of" "attribute" "on" "object"}] (last specs)))
    (is (= "arg-3/value" (get-in sheet ["reads" "to"])))
    (is (= "option-pane" (get menu "class")) "a menu of the values the attribute's schema lists")
    (is (= ["junior" "senior"] (map #(get % "value") (get menu "options"))))
    (is (= ["change" {"value" "ada"} {"value" ":person/rank"} {"value" "junior"} {"value" "senior"}]
           (loop/accepted t cmd {"object" "ada" "attribute" ":person/rank" "from" "junior" "to" "senior"})))))

(deftest a-view-that-accepts-a-command-is-a-pane-tree-for-a-sheet
  (g/adapt! objects/adapter)
  (let [snap  {:db @#'conformance/db :schema @#'conformance/schema}
        lib   (#'conformance/library)
        tree  (-> (ui/accept-panes snap lib "note" {"word" "=lace"} {}) json/write-str json/read-str)
        gadgets (->> (tree-seq coll? seq (get tree "root")) (filter map?) (keep #(get % "gadget")))]
    (is (= "Note" (get tree "title")))
    (is (= {"word" "word-field/value" "year" "year-menu/value"} (get tree "args"))
        "each argument read from the live source of a gadget")
    (is (= [["text-field" "lace" "word-field/value"] ["option-pane" "year-menu/value"]]
           (map (fn [g] (if (= "text-field" (get g "class"))
                          [(get g "class") (get g "value") (get g "live")]
                          [(get g "class") (get g "live")]))
                gadgets))
        "the field holds the value the command had, bare; no callback, a live name")
    (is (seq (get (second gadgets) "options")) "the menu's options: its source's rows")
    (is (nil? (ui/accept-panes snap lib "pick" {} {})) "no view accepts that command")
    (testing "an argument of a type some view accepts is asked for by that view, named for the argument"
      (let [specs [["from" "place"] ["to" "place"] ["who" "person"]]
            tree  (-> (ui/accept-panes snap lib "" {"to" "london"} {:specs specs :doc "Go"}) json/write-str json/read-str)
            gadgets (->> (tree-seq coll? seq (get tree "root")) (filter map?) (keep #(get % "gadget")))]
        (is (= {"from" "arg-0.chosen/value" "to" "arg-1.chosen/value" "who" "arg-2/value"} (get tree "args")))
        (is (= [["option-pane" "arg-0.chosen/value"] ["option-pane" "arg-1.chosen/value"] ["text-field" "arg-2/value"]]
               (map (juxt #(get % "class") #(get % "live")) gadgets)))
        (is (some #(= "london" (get % "value")) (get (first gadgets) "options")))
        (is (= "london" (get (second gadgets) "value")) "what the command has is chosen")))))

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

(deftest what-is-being-shown-is-the-routers-live-data
  (let [table {"commands" {"show-page" {"args" [["page" "any"]]}
                           "show-ui"   {"args" [["name" "any"]]}
                           "show-home" {"args" []}}}
        rows  [["/" "show-home"] ["/ui" "show-ui" {:name ""}] ["/ui/{name*}" "show-ui"]
               ["/m/ingest" "show-ui" {:name "ingest"}] ["/{page*}" "show-page"]]
        ;; an application's own: a page is of the part "page", home is the index
        app   (fn [[command page]]
                (case command
                  "show-home" {"part" "index" "kind" "index" "path" "index.md"}
                  "show-page" {"ref" page "part" "page" "kind" "page" "path" (str "wiki/" page ".md")}
                  nil))]
    (testing "a UI shown: its name and the part, as the browser's router publishes them"
      (is (= [["ui:browse" "ui" nil] ["route:ui" "ui" nil]] (loop/current table rows "/ui/browse")))
      (is (= [["route:ui" "ui" nil] ["ui:" "ui" nil]] (loop/current table rows "/ui"))
          "the list of UIs: the route's own row first, and its key once")
      (is (= [["route:ui" "ui" nil] ["ui:" "ui" nil]] (loop/current table rows "/ui/")) "a slash ending it is not read"))
    (testing "a route at a fixed address is called by its last segment, before the rest (facts#1505cace)"
      (is (= [["route:ingest" "ui" nil] ["ui:ingest" "ui" nil] ["route:ui" "ui" nil]]
             (loop/current table rows "/m/ingest" app))
          "a UI at an address of its own: the route, then the UI, then the part")
      (is (= [["route:ingest" "ui" nil] ["ui:ingest" "ui" nil] ["route:ui" "ui" nil]] (loop/current table rows "/ui/ingest" app))
          "the same UI at the address every UI has shows the same screen, and is called by its row first: the most specific row of what the address runs (facts#71a7880d, facts#e641ca8b)")
      (is (= ["show-ui" "ingest"] (loop/address table rows "/ui/ingest")) "and runs what it always ran")
      (is (= [["route:index" "index" "index.md"]] (loop/current table rows "/" app))
          "the root has no segment to be called by: what the application says, and no more")
      (is (= [] (loop/current table rows "/")) "and nothing, where no application says"))
    (testing "what the framework cannot say is the application's"
      (is (= [] (loop/current table rows "/usury")) "nothing, with no application to say")
      (is (= [["usury" "page" "wiki/usury.md"] ["route:page" "page" "wiki/usury.md"]]
             (loop/current table rows "/usury" app)))
      (is (= [["route:index" "index" "index.md"]] (loop/current table rows "/" app))))
    (testing "the most particular row first: a port that marks one entry takes the first it has"
      (is (= ["usury" "route:page"] (map first (loop/current table rows "/usury" app)))))
    (is (= [] (loop/current table [["/ui/{name}" "show-ui"]] "/elsewhere" app)) "no route fits")
    (testing "the rows are the ones the browser's router makes (routes/current-rows)"
      (is (= [["a" "page" "p"] ["route:page" "page" "p"]]
             (routes/current-rows {"ref" "a" "part" "page" "kind" "page" "path" "p"})))
      (is (= [["route:graph" "graph" nil]]
             (routes/current-rows {"route" "route:graph" "part" "graph" "kind" "graph"}))
          "a route called what its part is: one row")
      (is (= "route:ingest" (routes/own (routes/compile-routes rows) "/m/ingest")))
      (is (nil? (routes/own (routes/compile-routes rows) "/ui/browse")) "a pattern that catches something")
      (is (= "route:ingest" (routes/own (routes/compile-routes rows) "/ui/ingest")) "what the address runs is shown at /m/ingest")
      (is (nil? (routes/own (routes/compile-routes rows) "/")) "no segment to be called by")
      (is (nil? (routes/own (routes/compile-routes rows) "/usury")))
      (is (= [] (routes/current-rows {}))))))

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

(deftest every-screen-has-its-address-and-the-address-its-screen
  ;; facts#65006850: UIs, then Tickets, marked UIs — the screen reached by a link was
  ;; shown at the address any UI has, not at its own
  (let [table {"commands" {"show-page" {"args" [["page" "any"]]}
                           "show-ui"   {"args" [["name" "any"]]}
                           "show-home" {"args" []}
                           "show-annotation" {"args" [["id" "any"]]}}}
        rows  [["/" "show-home"] ["/graph" "show-ui" {:name "graph"}] ["/ui" "show-ui" {:name ""}]
               ["/ui/{name*}" "show-ui"] ["/ann:{id}" "show-annotation"]
               ["/m/ingest" "show-ui" {:name "ingest"}] ["/m/tickets" "show-ui" {:name "tickets"}]
               ["/{page*}" "show-page"]]
        app   (fn [[command page]]
                (case command
                  "show-home" {"part" "index"}
                  "show-page" {"ref" page "part" "page"}
                  "show-annotation" {"part" "page"}
                  nil))]
    (testing "for each route: the command its address runs is shown at that address, and what is shown there is called by it"
      (doseq [address ["/" "/graph" "/ui" "/ui/browse" "/ann:x" "/m/ingest" "/m/tickets" "/usury"]]
        (let [command (loop/address table rows address)]
          (is (some? command) address)
          (is (= address (get (loop/executed table rows command {}) "path")) address)
          (is (seq (loop/current table rows address app)) address))))
    (testing "the tickets UI, reached from the list of UIs, is at /m/tickets, and marks Tickets first"
      (is (= "/m/tickets" (get (loop/executed table rows ["show-ui" "tickets"] {}) "path")))
      (is (= "route:tickets" (ffirst (loop/current table rows "/m/tickets" app)))))
    (testing "a typed or old /ui/tickets shows Tickets and marks Tickets: the least surprising route (facts#71a7880d, facts#e641ca8b)"
      (is (= ["show-ui" "tickets"] (loop/address table rows "/ui/tickets")))
      (is (= [["route:tickets" "ui" nil] ["ui:tickets" "ui" nil] ["route:ui" "ui" nil]]
             (loop/current table rows "/ui/tickets" app))))))

;; What can be done inside a view is the view's: a presentation of a pane says the
;; views it is drawn inside ("views"), and a gesture on it is resolved against their
;; translators over the document's, over the frame's.
(deftest a-gesture-inside-a-view-runs-the-views-own
  (g/adapt! objects/adapter)
  (let [tree   (conformance/scoped-tree)
        t      (get tree "table")
        kids   (get-in tree ["root" "children"])
        ;; the same person three times: in the document's table, in the view, in a view around the view
        of     (fn [pane] (first (filter #(and (map? %) (= "london" (get % "object")) (get % "type"))
                                         (tree-seq coll? #(if (map? %) (vals %) %) pane))))
        outer  {"eid" 4 "type" "person" "title" "Grace Hopper" "object" "grace"}
        inside (of (nth kids 1))
        around (of (nth kids 2))]
    (is (= ["person-known"] (get inside "views")))
    (is (= ["person-known" "person-around"] (get around "views")))
    (testing "outside any view: the document's translator, then the global table's"
      (is (= ["pick" "object"] (get (loop/gesture t {} outer "select") "command")))
      (is (= ["open" "object"] (get (loop/gesture t {} (dissoc inside "views") "select") "command")))
      (is (= ["describe" "object"] (get (loop/gesture t {} outer "describe") "command"))))
    (testing "inside the view: its own outranks the document's and the global table's"
      (is (= ["person-known.wave" "object"] (get (loop/gesture t {} inside "select") "command")))
      (is (= ["person-known.wave" "object"] (get (loop/gesture t {} (assoc outer "views" ["person-known"]) "select") "command"))
          "the document says what a click on a person does; inside the view the view says")
      (is (= ["describe" "object"] (get (loop/gesture t {} inside "describe") "command")) "what it does not say is as it was"))
    (testing "in a view around the view: the inner one's first, the outer's where the inner says nothing"
      (is (= ["person-known.wave" "object"] (get (loop/gesture t {} around "select") "command")))
      (is (= ["inspect" "object"] (get (loop/gesture t {} around "describe") "command"))))
    (testing "the menu and the pointer's line are the view's there"
      (is (= "Wave at them" (get (first (loop/menu t {} inside)) "label")))
      (is (not-any? #(= "Wave at them" (get % "label")) (loop/menu t {} outer)))
      (is (re-find #"click: Wave at them" (loop/pointer-doc t {} inside nil nil))))
    (testing "a tested translator of the view's applies where the server says, and only inside"
      (let [id      (str (some #(when (and (get % "tested") (get % "view")) (get % "id")) (get t "translators")))
            tested  {id {"grace" true}}
            by-view (fn [p] (some #(= ["inspect" "object"] (get % "command"))
                                  (filter #(= (get % "translator") (parse-long id)) (loop/menu t tested p))))]
        (is (by-view (assoc outer "views" ["person-known"])))
        (is (not (by-view outer)))
        (is (not (some #(= (get % "translator") (parse-long id)) (loop/menu t {} (assoc outer "views" ["person-known"])))))))
    (testing "a view's :drop translator takes a drop made inside the view (ticket:5b66bfa3)"
      (let [t      (update t "translators" conj
                           {"id" 99 "view" "person-known" "from" "person" "onto" "person" "to" "command" "gesture" "drop"
                            "priority" 0 "command" ["person-known.wave" "object"] "doc" "Wave"})
            within (assoc outer "views" ["person-known"])]
        (is (= ["person-known.wave" "object"] (get (loop/drop-hit t {} within within) "command")))
        (is (nil? (loop/drop-hit t {} within outer)) "let go outside it")
        (is (nil? (loop/drop-hit t {} outer within)) "dragged from outside it")
        (is (loop/drop-target? t within) "a port offers a drop there")
        (is (not (loop/drop-target? t outer)) "and nowhere else")))
    (testing "the view's command runs from the one table: the port looks it up as any other"
      (is (= {"state" {"who" "ada"} "changed" false "effects" [["describe" inside]]}
             (loop/run t ["person-known.wave" "object"] {"object" inside} {"who" "ada"})))
      (is (= {"arg" "who" "type" "entity" "index" 0 "doc" "Wave at them"}
             (dissoc (get (loop/run t ["person-known.wave"] {} {}) "wanting") "naming"))))
    (testing "over a frame's table the view's are kept, each once"
      (let [frame (assoc t "translators" (vec (remove #(get % "view") (get t "translators"))))
            both  (loop/inherit t t)]
        (is (= ["person-known.wave" "object"] (get (loop/gesture (loop/inherit frame t) {} inside "select") "command")))
        (is (= (count (get t "translators")) (count (get both "translators"))))
        (is (= ["person-known.wave" "object"] (get (loop/gesture (loop/inherit t {}) {} inside "select") "command"))
            "a view with no table of its own shown in a frame: the frame's, the views' with it")))))

(deftest a-documents-toolbar-command-is-in-the-toolbar-while-it-is-shown
  ;; the frame's table, and a document's whose own command names a toolbar group
  (let [doc   (fn [commands] (ui/parse (str "{:ui/title \"T\" :ui/state {:x nil} :ui/sources {} :ui/commands "
                                            commands " :ui/layout [:stack]}")))
        frame (ui/table (doc "{}"))
        shown (ui/table (doc (str "{:start-over {:doc \"Start over\" :args [] :do [[:clear :x]]"
                                  " :toolbar \"recipes\" :label \"Start Over\" :symbol \"arrow.counterclockwise\" :order 5}"
                                  " :quiet {:doc \"Names no group\" :args [] :do [[:clear :x]]}}")))
        names (fn [t] (mapv first (loop/toolbar t)))]
    (is (empty? (ui/check (doc "{:start-over {:doc \"Start over\" :args [] :do [[:clear :x]] :toolbar \"recipes\" :symbol \"star\"}}"))))
    (testing "the frame alone: its own (the palette's), the last"
      (is (= ["command-palette"] (names frame))))
    (testing "a document shown: its table over the frame's — its command that names a group is in the toolbar, before the frame's own"
      (let [t (loop/inherit frame shown)]
        (is (= ["start-over" "command-palette"] (names t)))
        (is (= ["start-over" "recipes" "Start Over" "Start over" "arrow.counterclockwise" false "" "" "button" "" false nil]
               (first (loop/toolbar t))))
        (is (not-any? #{"quiet"} (names t)) "one that names no group is in no toolbar")))
    (testing "the document left: the frame's table is in force again, and the command is gone"
      (is (= ["command-palette"] (names (loop/inherit frame nil)))))
    (testing "a view's own command takes no place in the frame, whatever it says"
      (let [t (assoc-in (loop/inherit frame shown) ["commands" "card.wave"]
                        {"doc" "Wave" "view" "card" "toolbar" "recipes" "symbol" "hand.wave"})]
        (is (= ["start-over" "command-palette"] (names t)))))
    (testing "one with a condition says so: a port asks whether it applies (`disabled`)"
      (let [t (assoc-in (loop/inherit frame shown) ["commands" "start-over" "ops"] ["edit"])]
        (is (true? (nth (first (loop/toolbar t)) 5)))
        (is (some #{"start-over"} (loop/disabled (assoc t "ops" ["read"]) {})))))))

;; A view's table inherits from its frame's: its own commands and translators first,
;; the frame's beneath them — the router's commands reachable from any view, even one
;; with no table of its own.
(deftest a-views-table-inherits-from-its-frames
  (let [frame {"root" "entity" "types" {"page" ["entity"]}
               "commands" {"show-page" {"args" [["page" "any"]]} "open" {"args" [["object" "entity"]]}}
               "translators" [{"id" 0 "gesture" "select" "from" "entity" "command" ["open" "object"] "global" true}
                              {"id" 1 "gesture" "menu" "from" "entity" "command" ["show-page" "object"]}]}
        view  {"commands" {"open" {"args" [["object" "entity"]] "doc" "the view's own"}
                           "ask-file" {"args" [["name" "any"]]}}
               "translators" [{"id" 0 "gesture" "select" "from" "entity" "command" ["open" "object"] "global" true}]}
        t     (loop/inherit frame view)]
    (is (= #{"show-page" "open" "ask-file"} (set (keys (get t "commands")))))
    (is (= "the view's own" (get-in t ["commands" "open" "doc"])) "the view's command outranks the frame's")
    (is (= [["open" "object"] ["show-page" "object"]] (mapv #(get % "command") (get t "translators")))
        "the view's translators, then the frame's it lacks, each once")
    (is (= [0 1] (mapv #(get % "id") (get t "translators"))))
    (is (= {"page" ["entity"]} (get t "types")))
    (is (= (assoc frame "translators" (get frame "translators")) (loop/inherit frame nil)) "a view with no table: the frame's")
    (is (= ["show-page" "x"] (loop/address (loop/inherit frame {}) [["/{page*}" "show-page"]] "/x"))
        "an address followed from a view with no table of its own")))

(deftest session-sheet-address-and-history-transitions-live-in-the-loop
  (g/adapt! objects/adapter)
  (let [snap   {:db @#'conformance/db :schema @#'conformance/schema}
        lib    (#'conformance/library)
        t      (table)
        asking (get (loop/run t ["note" {"value" "=lace"}] {} {}) "asking")
        view   (-> (ui/accept-panes snap lib "note" {"word" {"value" "=lace"}} {}) json/write-str json/read-str)
        sheet  (loop/prepare-sheet asking view)
        plain  (loop/prepare-sheet (get (loop/run t ["set-slot" "word"] {} {}) "asking") nil)]
    (testing "prepare-sheet walks accepting views and populates fallback sheets without stripping user '='"
      (is (= "Note" (get sheet "title")))
      (is (= {"word" "word-field/value" "year" "year-menu/value"} (get sheet "reads")))
      (is (= "=lace" (get-in sheet ["live" "word-field/value"])))
      (is (seq (get-in sheet ["live" "year-menu/value"])))
      (is (= {"title" "Put a value in a slot"
              "reads" {"slot" "slot" "value" "value"}
              "live"  {"slot" "word" "value" ""}
              "remember" {}}
             plain)))
    (testing "a gadget that remembers begins on what the port kept, where it is still an option"
      (let [menu {"title" "Ask" "args" {"model" "m/value"}
                  "root" {"children" [{"gadget" {"class" "option-pane" "live" "m/value" "remember" "ask-model" "value" "a"
                                                 "options" [{"value" "a" "text" "A"} {"value" "b" "text" "B"}]}}
                                      {"gadget" {"class" "text-field" "live" "q/value" "value" ""}}]}}
            held (fn [remembered] (get-in (loop/prepare-sheet asking menu remembered) ["live" "m/value"]))]
        (is (= "a" (held nil)) "nothing kept: what it was drawn with")
        (is (= "b" (held {"ask-model" "b"})))
        (is (= "a" (held {"ask-model" "gone"})) "no longer offered")
        (is (= "a" (held {"other" "b"})))
        (is (= {"m/value" "ask-model"} (get (loop/prepare-sheet asking menu nil) "remember")))
        (is (= {"year-menu/value" "note-year"} (get sheet "remember"))
            "an accepting view's menu that names what it remembers is kept under that name")))
    (testing "give splices a pointed-at argument into the command at its 0-based index"
      (is (= ["meet" nil "accepted:word"] (loop/give ["meet"] 1 "accepted:word"))))
    (testing "parse-address and state-query handle anchors, external schemes, queries, and fragments"
      (is (= {"anchor" "ann:x"} (loop/parse-address "#ann%3Ax")))
      (is (= {"external" true} (loop/parse-address "https://example.org/x")))
      (is (= {"path" "/ui/browse" "shown" "/ui/browse?entity=x#here" "query" {"entity" "x"} "fragment" "here"}
             (loop/parse-address "/ui/browse?entity=x#here")))
      (is (= {"q" "[:find ?e]" "in" "c"}
             (get (loop/parse-address "/graph?q=%5B%3Afind+%3Fe%5D&in=a%20b&in=c") "query")))
      (is (= "path=ada%7Clondon&word=%3Dlace"
             (loop/state-query {"word" "=lace" "who" nil "path" "ada|london"})))
      (is (= "path=ada%7Clondon"
             (loop/state-query {"path" ["ada" "london"] "none" []}))
          "a path held as a vector is written as its text always was")
      (is (= "path=a%5C%7Cb%7Cc" (loop/state-query {"path" ["a|b" "c"]})) "a | inside a ref is escaped"))
    (testing "a drill extends the path a slot holds, as a vector: from text, from a vector, from nothing"
      (let [t   {"commands" {"drill" {"args" [["object" "entity"]] "do" [["drill" "path" "object"]]}}}
            run (fn [state given] (get-in (loop/run t ["drill" "object"] (merge {"object" grace} given) state) ["state" "path"]))]
        (is (= ["grace"] (run {"path" nil} {})))
        (is (= ["ada" "grace"] (run {"path" "ada|london"} {"depth" 0})))
        (is (= ["ada" "london" "grace"] (run {"path" ["ada" "london"]} {"depth" 1})))
        (is (= ["a|b" "grace"] (run {"path" ["a|b"]} {"depth" 0})) "a ref that holds a | is one ref")
        (is (false? (get (loop/run t ["drill" "object"] {"object" grace "depth" 0} {"path" ["ada" "grace"]}) "changed")))))
    (testing "history-step manages visit, replace, back, and forward transitions"
      (let [s0 {"address" nil "back" [] "forward" []}
            s1 (loop/history-step s0 {"op" "visit" "to" "/a"})
            s2 (loop/history-step s1 {"op" "visit" "to" "/b"})
            s2r (loop/history-step s2 {"op" "visit" "to" "/noted#ann:x" "history" "replace"})
            b1 (loop/history-step s2r {"op" "back"})
            f1 (loop/history-step b1 {"op" "forward"})]
        (is (= {"address" "/a" "back" [] "forward" []} s1))
        (is (= {"address" "/b" "back" ["/a"] "forward" []} s2))
        (is (= {"address" "/noted#ann:x" "back" ["/a"] "forward" []} s2r))
        (is (= {"target" "/a" "address" "/a" "back" [] "forward" ["/noted#ann:x"]} b1))
        (is (= {"target" "/noted#ann:x" "address" "/noted#ann:x" "back" ["/a"] "forward" []} f1))
        (is (nil? (loop/history-step s0 {"op" "back"})))))))


(deftest a-command-that-is-not-enabled-is-not-run
  ;; ticket:47c5e005: the operations the session holds are the table's "ops"; a
  ;; command's :when is answered with the tree ("tested"'s "commands")
  (g/adapt! objects/adapter)
  (let [t (-> (table)
              (assoc-in ["commands" "pick" "ops"] ["edit"])
              (assoc-in ["commands" "set-slot" "tested"] true))]
    (testing "an operation the session lacks: no gesture runs it, no menu offers it, and it is not run"
      (let [t (assoc t "ops" ["read"])]
        (is (= ["open" "object"] (get (loop/gesture t {} grace "select") "command"))
            "the document's translator does not apply: the global one does")
        (is (not-any? #(= "pick" (first (get % "command"))) (loop/menu t {} grace)))
        (is (= {"disabled" {"command" "pick" "doc" "Show whom they know"}}
               (loop/run t ["pick" "object"] {"object" grace} {"who" "ada"} {})))
        (is (some #{"pick"} (loop/disabled t {})))
        (is (not (loop/enabled? t {} "pick")))))
    (testing "held, or not said: it runs as it always did"
      (is (= {"who" "grace"} (get (loop/run (assoc t "ops" ["edit" "read"]) ["pick" "object"] {"object" grace} {"who" "ada"} {}) "state")))
      (is (= {"who" "grace"} (get (loop/run t ["pick" "object"] {"object" grace} {"who" "ada"}) "state"))))
    (testing "a :when: enabled only where the answers say so"
      (is (= {"disabled" {"command" "set-slot" "doc" "Put a value in a slot"}}
             (loop/run t ["set-slot" "word" {"value" "lace"}] {} {})))
      (is (= {"word" "=lace"}
             (get (loop/run t ["set-slot" "word" {"value" "lace"}] {} {} {"commands" {"set-slot" true}}) "state")))
      (is (= ["set-slot"] (filter #{"set-slot"} (loop/disabled t {}))))
      (is (empty? (filter #{"set-slot"} (loop/disabled t {"commands" {"set-slot" true}})))))
    (testing "a table that inherits keeps what the session may do"
      (is (= ["read"] (get (loop/inherit {"ops" ["read"] "commands" {}} {"commands" {"x" {}}}) "ops"))))))

(deftest an-argument-a-command-lacks-is-what-its-slot-holds
  ;; ticket:44fe1cd9: [name type {"slot" slot}] — run with nothing given (a key, a
  ;; toolbar's item, the palette), the command is about what the document shows
  (g/adapt! objects/adapter)
  (let [t (-> (table)
              (assoc-in ["commands" "greet"] {"doc" "Greet" "args" [["who" "person" {"slot" "who"}]]
                                              "do" [["describe" "who"]]})
              (assoc-in ["commands" "tell"] {"doc" "Tell" "args" [["who" "person" {"slot" "who"}] ["what" "any"]]
                                             "do" [["describe" "who"] ["copy" "what"]]}))]
    (testing "run with nothing given, it has the object the slot holds"
      (is (= {"state" {"who" "ada"} "changed" false "effects" [["describe" {"type" "person" "object" "ada"}]]}
             (loop/run t ["greet"] {} {"who" "ada"}))))
    (testing "one it is given outranks the slot"
      (is (= [["describe" grace]] (get (loop/run t ["greet" "object"] {"object" grace} {"who" "ada"}) "effects"))))
    (testing "an empty slot: the object is wanted, as any it lacks"
      (is (= {"arg" "who" "type" "person" "index" 0}
             (select-keys (get (loop/run t ["greet"] {} {"who" nil}) "wanting") ["arg" "type" "index"]))))
    (testing "what else it lacks is asked for in its sheet, which holds what the slot gave"
      (let [asking (get (loop/run t ["tell"] {} {"who" "ada"}) "asking")]
        (is (= [{"arg" "who" "type" "person" "value" "ada"} {"arg" "what" "type" "any"}] (get asking "args"))
            "and the slot is not said as a kind of value (\"is\")")
        (is (= [["describe" {"type" "person" "object" "ada"}] ["copy" {"value" "hello"}]]
               (get (loop/run t (loop/accepted t ["tell"] {"who" "ada" "what" "hello"})
                              {loop/accepted-key true} {"who" "grace"})
                    "effects"))
            "what the sheet gave is run, whatever the slot holds by then")))))

(deftest a-command-about-the-object-it-is-given-is-enabled-for-that-object
  ;; ticket:3d1df84d: "about" — the argument its :when asks about; the answers are
  ;; one for each object ({name {object-key true}})
  (g/adapt! objects/adapter)
  (let [t (-> (table)
              (assoc-in ["commands" "card.call"] {"doc" "Call on them" "args" [["who" "person"]] "view" "card"
                                                  "do" [["describe" "who"]] "tested" true "about" "who"})
              (assoc-in ["commands" "ring"] {"doc" "Ring" "args" [["who" "person" {"slot" "who"}]]
                                             "do" [["describe" "who"]] "tested" true "about" "who"})
              (update "translators" conj {"id" 98 "from" "person" "to" "command" "gesture" "menu" "priority" 0
                                          "view" "card" "command" ["card.call" "object"] "doc" "Call on them"}))
        answers {"commands" {"card.call" {"grace" true} "ring" {"grace" true}}}
        ada     {"eid" 3 "type" "person" "object" "ada"}
        inside  (fn [p] (assoc p "views" ["card"]))
        offers? (fn [p] (boolean (some #(= "card.call" (first (get % "command"))) (loop/menu t answers (inside p)))))]
    (testing "run with the object, it is run where the answer for that object says so"
      (is (= [["describe" grace]] (get (loop/run t ["card.call" "object"] {"object" grace} {} answers) "effects")))
      (is (= {"disabled" {"command" "card.call" "doc" "Call on them"}}
             (loop/run t ["card.call" "object"] {"object" ada} {} answers)))
      (is (= {"disabled" {"command" "card.call" "doc" "Call on them"}}
             (loop/run t ["card.call" "ada"] {} {} answers))
          "a gadget's command, the object written in it"))
    (testing "lacking the object, it is asked for — and asked about once it is given"
      (is (contains? (loop/run t ["card.call"] {} {} answers) "wanting"))
      (is (contains? (loop/run t (loop/give ["card.call"] 0 ada) {} {} answers) "disabled")))
    (testing "a view's translator applies by the presentation the gesture is on"
      (is (offers? grace))
      (is (not (offers? ada))))
    (testing "asked of a command as written"
      (is (loop/enabled? t answers ["card.call" "grace"] {} {}))
      (is (not (loop/enabled? t answers ["card.call" "ada"] {} {})))
      (is (loop/enabled? t answers ["card.call" "object"] {"object" grace} {})))
    (testing "an argument taken from a slot: answered for what the slot holds, by name too"
      (is (= [["describe" {"type" "person" "object" "grace"}]]
             (get (loop/run t ["ring"] {} {"who" "grace"} answers) "effects")))
      (is (contains? (loop/run t ["ring"] {} {"who" "ada"} answers) "disabled"))
      (is (some #{"ring"} (loop/disabled t answers {"who" "ada"})))
      (is (not-any? #{"ring"} (loop/disabled t answers {"who" "grace"})))
      (is (not-any? #{"ring" "card.call"} (loop/disabled t answers))
          "with no state, which object is not known: not held back by name"))))

(deftest an-applications-effect-is-said-in-the-frameworks
  ;; what the browser's application does in its own script, said once by its core for
  ;; every port (api/effects!): the port does only what the framework names
  (let [says (fn [[effect & args] state]
               (case effect
                 "go-near" [["navigate" {"object" (get state "page") "href" (str "/near/" (get state "page"))}]]
                 "twice"   [["copy" (first args)] ["copy" (first args)]]
                 "nothing" []
                 nil))
        out  {"state" {"page" "p"} "changed" false
              "effects" [["go-near"] ["show-ui" {"value" "x"}] ["twice" {"value" "t"}] ["nothing"]]}]
    (is (= [["navigate" {"object" "p" "href" "/near/p"}] ["show-ui" {"value" "x"}]
            ["copy" {"value" "t"}] ["copy" {"value" "t"}]]
           (get (loop/said-as out says) "effects"))
        "each said in its place, in order, with the state the command left; one not said, as it was")
    (is (= out (loop/said-as out nil)) "with nothing to say, as it was")
    (is (= {"asking" {}} (loop/said-as {"asking" {}} says)) "what did not run has no effects to say")))

(deftest a-pending-view-says-what-it-needs
  (let [entry {"tag" "v" "title" "V" "pending" {"object" "=1815" "view" "v" "type" "year"}}
        drawn {"name" "u" "state" {"a" "x" "b" nil} "basis" "1"}
        want  (fn [more] (loop/view-wanted (merge drawn more) entry "s"))]
    (is (= {"path" "/api/ui-view"
            "body" {"name" "u" "state" {"a" "x" "b" nil} "object" "=1815" "view" "v" "type" "year" "form" "pane" "have" "s"}}
           (:request (want {}))))
    (is (= (:key (want {})) (:key (want {"state" {"a" "x"}}))) "a slot left empty is the slot not set")
    (is (not= (:key (want {})) (:key (want {"basis" "2"}))) "drawn over something else, it is another")
    (is (not= (:key (want {})) (:key (want {"state" {"a" "y"}}))))
    (is (nil? (:key (want {"basis" nil}))))
    (is (= {:draw true} (want {"offline" true})))
    (is (nil? (loop/view-wanted drawn (dissoc entry "pending") nil)) "a view with its pane leaves nothing to ask")))

(deftest a-mode-puts-a-tools-commands-in-force
  ;; ticket:6c6427bb: what the browser's client/mode! does, as data
  (let [table  {"commands" {"pick" {"args" [["who" "any"]] "do" [["set" "who" "who"]]}
                            "save" {"doc" "The page's" "args" [] "do" [["save-page"]]}}}
        mode   {"commands" {"save" {"doc" "The tool's" "args" [] "do" [["tool-save"]] "tested" true "toolbar" "work"}
                            "take" {"args" [["it" "any"]] "do" [["set" "held" "it"]]}}
                "state" {"held" "a"} "holds" {}}
        in     (loop/in-mode table mode)
        tested (loop/mode-tested {"commands" {"save" true "other" true}} mode)
        run    (fn [command mode tested] (loop/run-in-mode in command {} {"who" "x"} tested mode))]
    (is (= "The tool's" (get-in in ["commands" "save" "doc"])) "its own are over the rest")
    (is (= table (loop/in-mode table nil)))
    (is (= ["save"] (map first (loop/toolbar in))) "one that names a group is in the bar")
    (is (= {"other" true} (get tested "commands")) "whether one of its own applies is the tool's to say, and nobody else's")
    (is (= {"disabled" {"command" "save" "doc" "The tool's"} "mode" true} (run ["save"] mode tested)))
    (let [mode (assoc mode "holds" {"save" true})]
      (is (= {"mode" true "state" {"held" "a"} "changed" false "effects" [["tool-save"]]}
             (run ["save"] mode (loop/mode-tested {} mode)))))
    (is (= {"mode" true "state" {"held" "b"} "changed" true "effects" []} (run ["take" "b"] mode tested))
        "its commands set its state")
    (is (= {"state" {"who" "y"} "changed" true "effects" []} (run ["pick" "y"] mode tested))
        "any other is the UI's, on the UI's")))

(deftest a-menu-of-commands-runs-the-one-chosen
  ;; ticket:761c71d4: the :moves gadget drawn as a menu — each option the command it
  ;; stands for, as JSON, chosen through run-chosen: that command is run in its place
  (g/adapt! objects/adapter)
  (let [t      (-> (table)
                   (assoc-in ["commands" "tell"] {"doc" "Tell" "args" [["who" "any"] ["what" "any"]]
                                                  "do" [["copy" "what"]]}))
        chosen (fn [& c] ["run-chosen" (json/write-str (vec c))])]
    (testing "the menu's command is the framework's"
      (is (= "command" (get-in t ["commands" "run-chosen" "runs"]))))
    (testing "a choice that asks for nothing is run at once"
      (is (= [["copy" {"value" "hi"}]] (get (loop/run t (chosen "tell" "ada" "=hi") {} {}) "effects"))))
    (testing "one that lacks a value asks in the sheet of the command chosen, and what the sheet gave runs that command"
      (let [asking (get (loop/run t (chosen "tell" "ada") {} {}) "asking")]
        (is (= "tell" (get asking "command")))
        (is (= ["tell" "ada" {"value" "hello"}] (loop/accepted t (chosen "tell" "ada") {"what" "hello"})))))
    (testing "the option that stands for what is held runs nothing"
      (is (= {"state" {"x" 1} "changed" false "effects" []} (loop/run t ["run-chosen" ""] {} {"x" 1}))))))

(deftest a-key-pressed-runs-what-the-table-binds-it-to
  ;; facts#cfa487f0: Home, End, Page Up and Page Down are commands of a table (the
  ;; wiki's frame's :main), each bound to its key; a port's key monitor reads which
  ;; key runs what, and writes none of it
  (let [t {"commands" {"scroll-top"       {"doc" "Scroll to the top" "args" [] "do" [["scroll" "top"]] "key" "Home"}
                       "scroll-bottom"    {"doc" "Scroll to the bottom" "args" [] "do" [["scroll" "bottom"]] "key" "End"}
                       "scroll-page-up"   {"doc" "Scroll up a page" "args" [] "do" [["scroll" "page-up"]] "key" "PageUp"}
                       "scroll-page-down" {"doc" "Scroll down a page" "args" [] "do" [["scroll" "page-down"]] "key" "PageDown"
                                           "ops" ["read"]}
                       "refresh"          {"doc" "Refresh" "args" [] "do" [["clear" "who"]] "key" "r"}
                       "find"             {"doc" "Find" "args" [] "do" [["clear" "who"]] "keys" "cmd+f"}
                       "not-a-key"        {"doc" "Nothing" "args" [] "do" [["clear" "who"]] "key" "Insert"}}}]
    (testing "the keys pressed with no modifier, each with the command it runs: named keys and characters, never a chord"
      (is (= {"Home" "scroll-top" "End" "scroll-bottom" "PageUp" "scroll-page-up" "PageDown" "scroll-page-down" "r" "refresh"}
             (loop/bare-keys t {}))))
    (testing "a command that may not be run now has no key"
      (is (nil? (get (loop/bare-keys (assoc t "ops" ["edit"]) {}) "PageDown")))
      (is (= "scroll-page-down" (get (loop/bare-keys (assoc t "ops" ["read"]) {}) "PageDown"))))
    (testing "running one hands its scroll to the host, as the browser's loop does"
      (is (= [["scroll" "page-down"]] (get (loop/run t ["scroll-page-down"] {} {}) "effects"))))))

(deftest a-command-of-one-value-is-a-menu-of-the-values-it-may-take
  ;; facts#cfa487f0: a journal's Month is a command whose argument is a month, presented in
  ;; the toolbar as "choices": the port is told which commands those are and what each one's
  ;; argument stands at, and draws the menu the view that edits its kind holds
  (let [t {"commands" {"go-to-month" {"toolbar" "journal" "views" {"toolbar" "choices"}
                                      "args" [["page" "any" "log-month"]] "do" [["show-page" "page"]]}
                       "newer-month" {"toolbar" "journal" "views" {"toolbar" "segment"} "do" [["journal-step" "log" "newer"]]}
                       "two"         {"views" {"toolbar" "choices"} "args" [["a" "any" "k"] ["b" "any" "k"]]}}}]
    (testing "only a command of one valued argument, at what the state's slot of its name holds"
      (is (= [["go-to-month" "log-month" "log:2026-11"]] (loop/choosing t {"page" "log:2026-11"})))
      (is (= [["go-to-month" "log-month" "log"]] (loop/choosing t {"page" {"object" "log" "type" "log"}})))
      (is (= [["go-to-month" "log-month" nil]] (loop/choosing t {}))))
    (testing "what it offers is the first menu of the view's pane tree"
      (let [tree {"root" {"tag" "stack"
                          "children" [{"tag" "menu" "gadget" {"class" "option-pane" "value" "log:2026-12"
                                                              "options" [{"value" "log:2026-11" "text" "2026-11"}
                                                                         {"value" "log:2026-12" "text" "2026-12"}]}}]}}]
        (is (= {"options" [{"value" "log:2026-11" "text" "2026-11"} {"value" "log:2026-12" "text" "2026-12"}]
                "value" "log:2026-12"}
               (loop/choice-of tree))))
      (is (nil? (loop/choice-of {"root" {"tag" "field" "gadget" {"class" "text-field"}}}))
          "a field that completes is no menu: the value is asked in a sheet"))))

;; A view whose source says :follow is kept current by a port while it is shown
;; (ticket:2144b401): the core says what to ask and makes the pane again from each event,
;; and what it makes is the pane the server would make over the graph as it now is.

(def ^:private follow-schema
  {:object/id {:db/unique :db.unique/identity} :entity/isa {:db/cardinality :db.cardinality/many}})

(defn- people [& names]
  (d/db-with (d/empty-db follow-schema)
             (for [n names] {:object/id n :object/title n :object/type "person" :entity/isa ["person"] :person/state "waiting"})))

(def ^:private following
  "{:ui/title \"Queue\"
    :ui/state {:chosen nil}
    :ui/sources {:queue {:query [:find ?p ?s :where [?p :person/state ?s]] :follow true}
                 :count {:query [:find (count ?p) :where [?p :person/state _]] :follow true}
                 :names {:query [:find ?t :where [?p :object/title ?t]] :follow true}
                 :still {:query [:find ?t :where [?p :object/title ?t]]}}
    :ui/layout [:stack
                [:table {:source :queue :title \"Queue\" :columns [\"who\" nil] :chosen :chosen}]
                [:stat {:source :count :label \"waiting\"}]
                [:list {:source :names :limit 2}]
                [:list {:source :still}]
                [:text \"Words: never followed.\"]]}")

(defn- follow-panes [db state]
  (-> (ui/panes {:db db :schema {}} (ui/parse following) {:state state}) json/write-str json/read-str
      (get-in ["root" "children"])))

(deftest a-followed-pane-is-made-again-from-its-rows
  (g/adapt! objects/adapter)
  (let [before (follow-panes (people "ada") {:chosen "ada"})
        after  (follow-panes (people "ada" "grace" "hedy") {:chosen "ada"})
        payload (fn [db pane]
                  (let [{:strs [body]} (loop/follow-asked pane)
                        {:strs [query inputs view types headings]} body]
                    (-> (progress/payload {:db db :schema {}} query inputs view {:types types :headings headings})
                        json/write-str json/read-str)))]
    (testing "a view whose source is followed says what to ask; one that is not, and a page's text, say nothing"
      (is (= ["/api/follow" "/api/follow" "/api/follow" nil nil] (map #(get (loop/follow-asked %) "path") before)))
      (is (= "table" (get-in (loop/follow-asked (first before)) ["body" "view"])))
      (is (= (get (loop/follow-asked (first before)) "key") (get (loop/follow-asked (first after)) "key"))
          "the same source is the same stream, whatever its rows"))
    (testing "each event makes the pane the server makes over the graph as it now is, and it is drawn"
      (doseq [i [0 1 2]]
        (let [said (loop/follow-answered (nth before i) (payload (people "ada" "grace" "hedy") (nth before i)))]
          (is (= "draw" (get said "do")))
          (is (= (nth after i) (get said "pane")) (str "pane " i)))))
    (testing "an event that changes nothing keeps what is drawn; one with no rows is no drawing"
      (is (= {"do" "keep"} (loop/follow-answered (first before) (payload (people "ada") (first before)))))
      (is (= "keep" (get (loop/follow-answered (first before) {"type" "alive"}) "do")))
      (is (= "keep" (get (loop/follow-answered (first before) {"error" "bad query"}) "do"))))))

;; Every pane a session follows comes on one stream (facts#e0a96377, ticket:acf33e88):
;; the core says what to ask to make it carry what is followed, whose an event is, and
;; what a refusal means; the port sends the requests and routes by key.

(deftest the-panes-a-session-follows-come-on-one-stream
  (let [a {"query" "[:find ?x]" "inputs" [] "view" "table"}
        b {"query" "[:find ?y]" "inputs" [] "view" "stat"}]
    (testing "nothing followed: nothing asked"
      (is (= {"requests" [] "held" [] "opening" false} (loop/follow-requests {"followed" {}}))))
    (testing "no stream: one opened with every source followed, each with its key"
      (let [out (loop/follow-requests {"followed" {"a" a "b" b}})]
        (is (= [{"path" "/api/follow" "opens" true
                 "body" {"sources" [(assoc a "key" "a") (assoc b "key" "b")]}}]
               (get out "requests")))
        (is (= ["a" "b"] (get out "held")))
        (is (true? (get out "opening")))))
    (testing "while it is opening, nothing more is asked"
      (is (= [] (get (loop/follow-requests {"followed" {"a" a "b" b "c" b} "held" ["a" "b"] "opening" true}) "requests"))))
    (testing "once it said its id: what is followed and not carried is subscribed, what is carried and not followed let go"
      (is (= [{"path" "/api/follow/subscribe" "opens" false "body" {"stream" "s1" "sources" [(assoc b "key" "c")]}}
              {"path" "/api/follow/unsubscribe" "opens" false "body" {"stream" "s1" "keys" ["a"]}}]
             (get (loop/follow-requests {"followed" {"b" b "c" b} "held" ["a" "b"] "stream" "s1"}) "requests")))
      (is (= [] (get (loop/follow-requests {"followed" {"b" b} "held" ["b"] "stream" "s1"}) "requests"))
          "what it carries already is not asked again"))
    (testing "an event says whose it is"
      (is (= {"do" "opened" "stream" "s1"} (loop/follow-event {"type" "open" "stream" "s1"})))
      (is (= {"do" "route" "key" "a"} (loop/follow-event {"key" "a" "rows" []})))
      (is (= "keep" (get (loop/follow-event {"type" "alive"}) "do"))))
    (testing "a refusal: a stream gone is opened again; a source refused is let go; a failure asked again"
      (is (= "reopen" (loop/follow-refused "/api/follow/subscribe" 410)))
      (is (= "unfollow" (loop/follow-refused "/api/follow/subscribe" 403)))
      (is (= "unfollow" (loop/follow-refused "/api/follow" 404)))
      (is (= "again" (loop/follow-refused "/api/follow/subscribe" 0)))
      (is (= "again" (loop/follow-refused "/api/follow" 502))))))

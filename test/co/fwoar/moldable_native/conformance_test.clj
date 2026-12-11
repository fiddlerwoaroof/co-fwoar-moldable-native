(ns co.fwoar.moldable-native.conformance-test
  "The pane tree made by the core a native port runs (moldable-core.js, in a
  JavaScript engine) is the one the server makes: for every document the framework
  comes with and one that uses each native pane, over the same graph, library and
  state, the two are equal as data. The bundle is evaluated by node as one plain
  script, as JavaScriptCore evaluates it (test/conformance.mjs).

  It tests the bundle as built: run ./build.sh first after changing the framework's
  portable code or this library's."
  (:require [clojure.data.json :as json]
            [clojure.java.io :as io]
            [clojure.test :refer [deftest is testing]]
            [co.fwoar.moldable.builtin :as builtin]
            [co.fwoar.moldable.graph :as g]
            [co.fwoar.moldable.objects :as objects]
            [co.fwoar.moldable.ui :as ui]
            [datascript.core :as d]))

(def ^:private db
  (d/db-with (d/empty-db {:object/id    {:db/unique :db.unique/identity}
                          :object/links {:db/valueType :db.type/ref :db/cardinality :db.cardinality/many}
                          :type/name    {:db/unique :db.unique/identity}
                          :type/isa     {:db/cardinality :db.cardinality/many}
                          :entity/isa   {:db/cardinality :db.cardinality/many}})
             [{:type/name "person"} {:type/name "place"}
              {:db/id -1 :object/id "ada" :object/title "Ada Lovelace" :object/type "person"
               :entity/isa ["person"] :person/born 1815 :object/links [-2 -3]}
              {:db/id -2 :object/id "grace" :object/title "Grace Hopper" :object/type "person"
               :entity/isa ["person"] :person/born 1906}
              {:db/id -3 :object/id "london" :object/title "London" :object/type "place" :entity/isa ["place"]}]))

(def ^:private schema
  {":object/title" {":graph/doc" "what an object is called"}
   ":person/born"  {":graph/doc" "the year a person was born"}})

(def ^:private own-document
  "One document using every pane the framework draws natively, a waiting source,
  an HTML island (:markdown, :choose) and the document's own commands."
  (pr-str
   '{:ui/title "People"
     :ui/state {:who "ada" :where nil :path "ada|london" :word nil :tab nil :order nil}
     :ui/sources {:people {:query [:find ?p ?b :where [?p :person/born ?b]]}
                  :count  {:query [:find (count ?p) . :where [?p :entity/isa "person"]]}
                  :known  {:query [:find ?k :in $ ?p :where [?p :object/links ?k]] :inputs [[:state :who]]}
                  :there  {:query [:find ?p :in $ ?w :where [?p :object/links ?w]] :inputs [[:state :where]]}
                  :years  {:query [:find ?b :where [_ :person/born ?b]]}}
     :ui/commands {:pick   {:doc "Show whom they know" :args [[:who :person]] :do [[:set :who :who]]}
                   ;; asked for in the sheet of the view that accepts it (note-values)
                   :note   {:doc "Note a word and a year" :args [[:word :any] [:year :any]]
                            :do [[:set :word :word] [:set :where :year]]}
                   ;; asked before it runs
                   :forget {:doc "Forget who" :args [] :confirm "Forget whom they know?" :do [[:clear :who]]}}
     :ui/translators [{:from :person :gesture :select :command [:pick :object]}
                      ;; tested: only someone who knows someone
                      {:from :person :gesture :describe :command [:pick :object]
                       :when [:find ?k . :in $ ?p :where [?p :object/links ?k]]}]
     :ui/layout [:stack {}
                 [:heading {:level 2} "People"]
                 [:text "Who knows whom."]
                 [:row {:ratio [2 1] :align "stretch"}
                  [:table {:source :people :title "Born" :columns ["person" "year"]}]
                  [:section {:title "Known"}
                   [:list {:source :known}]
                   [:list {:source :there}]
                   [:list {:source :years :presents :year}]]]
                 [:stat {:source :count :label "people"}]
                 [:value {:slot :who :label "who"}]
                 [:button {:command [:pick] :label "Pick"}]
                 [:choose {:source :people :slot :who}]
                 [:markdown {:text "Some *text*."}]
                 [:region {:name "aside"}
                  [:input {:slot :word :label "Look for" :placeholder "a word"}]
                  [:input {:slot :word :rows 4}]
                  [:inspector {:slot :who :title "Who"}]
                  [:columns {:slot :path}]
                  ;; text read from a source: an entity as its title, a plain value as itself
                  [:label {:source :known} "knows"]
                  [:heading {:level 3 :source :known}]
                  [:text {:source :years}]
                  [:markdown {:source :years}]]
                 ;; more ways to lay out, and what every component takes
                 [:tabs {:titles ["Known" "Years"] :slot :word :id "tabs" :class "wide"}
                  [:panel {:title "Known"} [:list {:source :known}]]
                  [:tiles {:size "small"} [:stat {:source :count :label "people"}] [:text "a tile"]]]
                 [:details {:summary "More" :open true} [:divider] [:link {:to "/ui/browse" :label "Browse"}]]
                 [:object-view {:object [:state :who] :empty "nobody"}]
                 ;; items by a view of their type; a plain value by a view of its type;
                 ;; an inspector whose hidden views are not worked out
                 [:list {:source :people :view "person-brief"}]
                 [:tiles {:source :people :view ["year-people" "person-brief"]}]
                 [:object-view {:value "1815" :presents :year}]
                 [:object-view {:object [:state :who] :view "year-people"}]
                 ;; a table's column by a view of its type, sorted by what a slot holds
                 [:table {:source :people :views ["person-brief"] :sort :order}]
                 [:inspector {:slot :who :tab :tab}]]}))

(defn- documents []
  (concat (for [[n text] (merge (builtin/documents) (builtin/guide))] {"name" n "source" text "state" {}})
          [{"name" "own" "source" own-document "state" {}}
           {"name" "own-grace" "source" own-document "state" {"who" "grace"}}
           {"name" "own-empty" "source" own-document "state" {"who" nil "path" nil}}
           {"name" "own-missing" "source" own-document "state" {"who" "nobody" "word" "lace"}}
           {"name" "own-tab" "source" own-document "state" {"tab" "=person-brief"}}
           {"name" "own-sorted" "source" own-document "state" {"order" "=1 desc 1"}}]))

(def ^:private own-components
  "Composites of the tests' own, beside the framework's: a view that :accepts a
  command (the own document's :note), asking with a field and a menu; a brief view
  of a person, and a view of a plain value (a year)."
  {"person-brief"
   (pr-str
    '{:doc      "a person, briefly: the year they were born"
      :presents :person
      :title    "Brief"
      :order    60
      :props    {:object {:type :object :required true}}
      :sources  {:born {:query [:find ?b :in $ ?p :where [?p :person/born ?b]] :inputs [[:prop :object]]}}
      :layout   [:stat {:source :born :label "born"}]})
   "year-people"
   (pr-str
    '{:doc      "a year: who was born in it"
      :presents :year
      :title    "Born then"
      :props    {:object {:type :object :required true}}
      :sources  {:born {:query [:find ?p :in $ ?y :where [?p :person/born ?y]] :inputs [[:prop :object]]}}
      :layout   [:list {:source :born}]})
   "note-values"
   (pr-str
    '{:doc     "what noting needs: a word, and a year"
      :accepts :note
      :title   "Note"
      :props   {:word {:type :string :doc "the word to begin with"}}
      :args    {:word :typed :year :chosen}
      :sources {:typed  {:from :word-field :relation :value}
                :chosen {:from :year-menu :relation :value}
                :years  {:query [:find ?b :where [_ :person/born ?b]]}}
      :layout  [:stack
                [:field {:as :word-field :label "word" :value [:prop :word]}]
                [:menu {:as :year-menu :source :years :label "year" :remember "note-year"}]]})})

(defn components
  "The composites the tests draw with: the framework's and the tests' own."
  []
  (merge (builtin/components) own-components))

(defn- library [] (ui/load-library (components)))

(defn- on-the-jvm [{:strs [source state]}]
  (-> (ui/panes {:db db :schema schema} (ui/parse source)
                {:library (library) :state (into {} (for [[k v] state] [(keyword k) v]))})
      json/write-str json/read-str))

(defn inputs
  "What the core is given: the graph, the library and the documents (with their
  states) — as the Swift tests are given it too (co.fwoar.moldable-native.fixtures)."
  [docs]
  {"snapshot" {"db" (d/serializable db) "schema" schema}
   "library"  (components)
   "documents" docs})

(defn trees
  "Each document's pane tree as the server makes it, by name."
  [docs]
  (into (sorted-map) (for [{:strs [name] :as doc} docs] [name (on-the-jvm doc)])))

(defn all-documents [] (documents))

(defn- in-the-core [docs]
  (let [inputs (java.io.File/createTempFile "conformance" ".json")
        bundle "resources/co/fwoar/moldable_native/moldable-core.js"]
    (try
      (spit inputs (json/write-str (co.fwoar.moldable-native.conformance-test/inputs docs)))
      (let [p   (.start (ProcessBuilder. ["node" "test/conformance.mjs" bundle (str inputs)]))
            out (slurp (.getInputStream p))
            err (slurp (.getErrorStream p))]
        (when-not (zero? (.waitFor p)) (throw (ex-info (str "node failed: " err) {})))
        (json/read-str out))
      (finally (.delete inputs)))))

(defn- applicable-in-the-core
  "What the core answers for the own document's tested translators."
  [refs]
  (let [inputs (java.io.File/createTempFile "applicable" ".json")
        script (java.io.File/createTempFile "applicable" ".mjs")]
    (try
      (spit inputs (json/write-str {"snapshot" {"db" (d/serializable db) "schema" schema}
                                    "source" own-document "refs" refs}))
      (spit script (str "import fs from 'node:fs'; import vm from 'node:vm';\n"
                        "vm.runInThisContext(fs.readFileSync(process.argv[2], 'utf8'));\n"
                        "const i = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));\n"
                        "moldableCore.load(JSON.stringify(i.snapshot));\n"
                        "process.stdout.write(moldableCore.applicable(i.source, JSON.stringify(i.refs)));\n"))
      (let [p   (.start (ProcessBuilder. ["node" (str script) "resources/co/fwoar/moldable_native/moldable-core.js" (str inputs)]))
            out (slurp (.getInputStream p))]
        (.waitFor p)
        (json/read-str out))
      (finally (.delete inputs) (.delete script)))))

(deftest the-core-tests-translators-as-the-server-does
  (g/adapt! objects/adapter)
  (let [refs  ["ada" "grace" "london" "nobody"]
        here  (-> (ui/applicable {:db db :schema schema} (ui/parse own-document) refs) json/write-str json/read-str)]
    (is (= {"1" {"ada" true}} here) "only ada knows someone")
    (is (= here (applicable-in-the-core refs)))))

(deftest the-core-makes-the-servers-pane-trees
  (g/adapt! objects/adapter)
  (is (.isFile (io/file "resources/co/fwoar/moldable_native/moldable-core.js")) "the core is built (./build.sh)")
  (let [docs  (documents)
        there (in-the-core docs)]
    (testing "every document the framework comes with, and one that uses each native pane"
      (is (>= (count docs) 10))
      (doseq [{:strs [name] :as doc} docs]
        (testing name
          (let [here (on-the-jvm doc)]
            (is (some? (get here "root")) "the server makes a tree")
            (is (= here (get there name)))))))
    (testing "the trees are not trivially equal: the own document has native panes with rows"
      (let [root (get-in there ["own" "root"])]
        (is (= ["heading" "text" "row" "stat" "value" "button" "choose" "markdown" "region" "tabs" "details" "object-view"
                "list" "tiles" "object-view" "object-view" "table" "inspector"]
               (map #(get % "tag") (get root "children"))))
        (testing "items by a view of their type, a value by a view of its type, and lazy tabs"
          (let [[viewed tiles year misfit table lazy] (drop 12 (get root "children"))
                tabbed (last (get-in there ["own-tab" "root" "children"]))]
            (is (seq (get viewed "items")))
            (is (every? #(= "person-brief" (get % "view")) (get viewed "items")))
            (is (every? #(= "stat" (get-in % ["pane" "tag"])) (get viewed "items")))
            (is (every? #(= "person-brief" (get % "view")) (get tiles "items")) "the first of the views named that is a view of it")
            (is (= "year-people" (get year "view")))
            (is (= "=1815" (get year "object")))
            (is (= "no-view" (get-in misfit ["problem" "kind"])))
            (testing "a table's column by a view: the cell is the object still, with the view's pane"
              (is (seq (get table "rows")))
              (is (every? #(= "person-brief" (get-in % [0 "view"])) (get table "rows")))
              (is (every? #(= "stat" (get-in % [0 "pane" "tag"])) (get table "rows")))
              (is (every? #(string? (get-in % [0 "object"])) (get table "rows")))
              (is (every? #(not (map? (get % 1))) (get table "rows")) "a column with no view is as it was"))
            (is (= 0 (get-in lazy ["inspecting" "shown"])))
            (is (= 1 (count (filter #(contains? % "pane") (get-in lazy ["inspecting" "views"])))))
            (is (= "person-brief" (get-in tabbed ["inspecting" "views" (get-in tabbed ["inspecting" "shown"]) "tag"])))))
        (is (= ["aside"] (get-in there ["own" "regions"])))
        (is (= ["input" "input" "inspector" "columns" "label" "heading" "text" "markdown"]
               (map #(get % "tag") (get-in root ["children" 8 "children"]))))
        (let [[lbl hd txt] (drop 4 (get-in root ["children" 8 "children"]))]
          (is (= "knows" (first (get lbl "text"))))
          (is (< 1 (count (get lbl "text"))) "and whom, from the source")
          (is (= (rest (get lbl "text")) (get hd "text")))
          (is (every? string? (get txt "text"))))
        (is (not-any? #(contains? % "html") (get-in root ["children" 8 "children"])) "all drawn natively")
        (is (= "Ada Lovelace" (get-in root ["children" 8 "children" 2 "inspecting" "object" "title"])))
        (is (= ["ada" "london"] (map #(get % "ref") (get-in root ["children" 8 "children" 3 "panes"]))))
        (is (= ["set-slot" "path" "ada"] (get-in root ["children" 8 "children" 3 "panes" 1 "close" "activate"])))
        (is (= "ada" (get-in root ["children" 6 "gadget" "value"])) "the value chosen, not its text")
        (is (= ["Grace Hopper" 1906] ((juxt #(get-in % [0 "title"]) second)
                                      (first (filter #(= "grace" (get-in % [0 "object"]))
                                                     (get-in root ["children" 2 "children" 0 "rows"]))))))
        (is (= "doc" (first (get-in root ["children" 7 "doc"]))) "a piece of Markdown text is a document, drawn natively")))))

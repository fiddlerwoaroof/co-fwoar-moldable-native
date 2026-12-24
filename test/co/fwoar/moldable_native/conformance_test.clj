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
            [co.fwoar.moldable.recording :as recording]
            [co.fwoar.moldable.designing] ; the designer frame's components, as the store loads them: what says a document is the browser's
            [co.fwoar.moldable.files] ; the :files gadget, as the store and the core load it
            [co.fwoar.moldable.layout] ; the semantic combinators, as the store and the core load them
            [co.fwoar.moldable.progress] ; the workflow view, as they load it
            [co.fwoar.moldable.graph :as g]
            [co.fwoar.moldable.interact :as interact]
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
              {:db/id -3 :object/id "london" :object/title "London" :object/type "place" :entity/isa ["place"]}
              ;; an attribute's moves, as the schema's :graph/moves makes them: which year
              ;; a person born in 1815 may be said to be born in instead
              {:move/attribute :person/born :move/from 1815 :move/to 1816 :move/label "Later" :move/order 0}
              {:move/attribute :person/born :move/from 1815 :move/to 1814 :move/asks :object/title :move/order 1}
              {:move/attribute :person/born :move/from 1906 :move/to 1815 :move/order 2}]))

(def ^:private schema
  {":object/title" {":graph/doc" "what an object is called"}
   ":person/born"  {":graph/doc" "the year a person was born"}})

(def ^:private own-document
  "One document using every pane the framework draws natively, a waiting source
  and the document's own commands."
  (pr-str
   '{:ui/title "People"
     :ui/state {:who "ada" :where nil :path "ada|london" :word nil :tab nil :order nil}
     ;; the drill-down's path is a sequence: a vector in the state the tree carries
     :ui/slots {:path {:type [:entity]}}
     :ui/sources {:people {:query [:find ?p ?b :where [?p :person/born ?b]]}
                  :count  {:query [:find (count ?p) . :where [?p :entity/isa "person"]]}
                  :known  {:query [:find ?k :in $ ?p :where [?p :object/links ?k]] :inputs [[:state :who]]}
                  :there  {:query [:find ?p :in $ ?w :where [?p :object/links ?w]] :inputs [[:state :where]]}
                  :years  {:query [:find ?b :where [_ :person/born ?b]]}
                  :born   {:query [:find ?b :in $ ?p :where [?p :person/born ?b]] :inputs [[:state :who]]}}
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
                 ;; plain values by a view of their type — a list's items, a table's column —
                 ;; and a table with views and no slot: its first rows, as it is drawn
                 [:list {:source :years :presents :year :view "year-people"}]
                 [:table {:source :people :presents [nil :year] :views [nil "year-people"]}]
                 ;; rows edited in place (a gadget of its own class), a column of data
                 [:grid {:as :rows :columns ["word" ["year" :edn]] :rows "[[\"lace\" 1815] [\"moth\"]]"}]
                 ;; a value edited in place: what a slot holds, in a field; a new value
                 ;; runs the command
                 [:edit {:as :held :value [:state :word] :command [:set-slot :word] :label "Word"}]
                 ;; a file to import: nothing here reads files, and it says so
                 [:import {:slot :word}]
                 [:inspector {:slot :who :tab :tab}]
                 ;; a value edited in place where it stands in the graph: what a query
                 ;; holds now, and the command given it before the new value
                 [:edit {:as :year :current :born :command [:change [:state :who] ":person/born"] :label "Born"}]
                 ;; a value asked for: the view that edits its kind (files: the :files
                 ;; gadget, whose files the port holds)
                 [:acceptor {:type "files" :as :chosen :label "Files"}]]}))

(def ^:private moves-document
  "The moves a person may make from the year they were born: the framework's
  composite object-moves, a button each."
  (pr-str
   '{:ui/title "Moves"
     :ui/state {:who "ada"}
     :ui/layout [:stack {} [:object-moves {:object [:state :who]}]]}))

(def ^:private live-document
  "A frame's live data: what provides it (a :router's :current, a :commands'
  :toolbar, a :scroll-observer's :reading) and what follows each."
  (pr-str
   '{:ui/title "Live"
     :ui/sources {:years    {:query [:find ?b :where [_ :person/born ?b]]}
                  :current  {:from :route :relation :current}
                  :in-force {:from :commands :relation :toolbar}}
     :ui/layout [:stack {}
                 [:router {:as :route :routes [["/" "show-home"] ["/ui" "show-ui" {:name ""}] ["/ui/{name*}" "show-ui"]]}]
                 [:commands {:as :commands}]
                 [:toolbar {:source :in-force :without ["ask"]}]
                 [:links {:follows :current :items [["Home" "/" "ui:main"] ["UIs" "/ui" "ui:"]]}]
                 [:scroll-observer {:as :scroll :source :years}]]}))

(defn- documents []
  ;; every document the framework comes with that a port is given: not one that is a
  ;; part of a browser tool (ui/browser-only?: the designer's frame)
  (concat (for [[n text] (merge (builtin/documents) (builtin/guide))
                :when (not (ui/browser-only? (ui/parse text) {}))]
            {"name" n "source" text "state" {}})
          [{"name" "live" "source" live-document "state" {}}
           {"name" "own" "source" own-document "state" {}}
           {"name" "own-grace" "source" own-document "state" {"who" "grace"}}
           {"name" "own-empty" "source" own-document "state" {"who" nil "path" nil}}
           {"name" "own-missing" "source" own-document "state" {"who" "nobody" "word" "lace"}}
           {"name" "own-tab" "source" own-document "state" {"tab" "=person-brief"}}
           {"name" "own-sorted" "source" own-document "state" {"order" "=1 desc 1"}}
           ;; the moves an object may make from what it holds (the :moves gadget)
           {"name" "moves" "source" moves-document "state" {}}
           {"name" "moves-grace" "source" moves-document "state" {"who" "grace"}}]))

(def ^:private own-components
  "Composites of the tests' own, beside the framework's: a view that :accepts a
  command (the own document's :note), asking with a field and a menu; a brief view
  of a person, a view of a plain value (a year), and a view that accepts a type (a
  place)."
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
                [:menu {:as :year-menu :source :years :label "year" :remember "note-year"}]]})
   ;; a view that accepts a presentation type: how an argument that is a place is
   ;; asked for in a sheet (a menu of the places there are)
   "a-place"
   (pr-str
    '{:doc     "a place, chosen among those there are"
      :accepts {:type :place}
      :props   {:label {:type :string} :value {:type :string}}
      :value   :picked
      :sources {:places {:query [:find ?e :where [?e :entity/isa "place"]]}
                :held   {:query [:find ?r :in $ ?r] :inputs [[:prop :value]]}
                :picked {:from :chosen :relation :value}}
      :layout  [:menu {:as :chosen :source :places :label [:prop :label] :initial :held}]})})

(defn components
  "The composites the tests draw with: the framework's and the tests' own."
  []
  (merge (builtin/components) own-components))

(def ^:private scoped-components
  "A view with a table of its own (`:commands`, `:translators`), and one that is
  all of its drawing with another: what is done inside a view is the view's. They
  are kept out of `components` — every document's table would hold them, and the
  Swift fixtures with it — and drawn with by the tests of scoping alone."
  {"person-known"
   (pr-str
    '{:doc      "whom a person knows; inside it a click waves at one"
      :presents :person
      :title    "Knows"
      :order    70
      :props    {:object {:type :object :required true}}
      :sources  {:known {:query [:find ?k :in $ ?p :where [?p :object/links ?k]] :inputs [[:prop :object]]}}
      :commands {:wave {:doc "Wave at them" :args [[:who :entity]] :do [[:describe :who]]}
                 ;; enabled by the object it is given (ticket:3d1df84d): only one
                 ;; who knows somebody is called on
                 :call {:doc "Call on them" :args [[:who :person]] :do [[:describe :who]]
                        :when {:query [:find ?k . :in $ ?p :where [?p :object/links ?k]]
                               :inputs [[:arg :who]]
                               :enabled-by "Choose someone who knows somebody."}}}
      :translators [{:from :entity :gesture :select :command [:wave :object]}
                    ;; tested: only someone born in a year we know
                    {:from :person :gesture :menu :command [:inspect :object]
                     :when [:find ?b . :in $ ?p :where [?p :person/born ?b]]}]
      :layout   [:stack
                 [:list {:source :known}]
                 [:button {:command [:wave [:prop :object]] :label "Wave"}]
                 [:markdown {:text "An *island*."}]
                 [:button {:command [:call [:prop :object]] :label "Call"}]]})
   "person-around"
   (pr-str
    '{:doc      "a person's acquaintances, described on alt-click"
      :presents :person
      :title    "Around"
      :order    80
      :props    {:object {:type :object :required true}}
      :translators [{:from :entity :gesture :describe :command [:inspect :object]}]
      :layout   [:person-known {:object [:prop :object]}]})
   ;; a view whose whole drawing is one invisible component (:grid, an HTML island,
   ;; stood here until ticket:2240f78f made it a gadget; the behaviours' marks are
   ;; panes since ticket:50b2307d, so the framework has no island left)
   "person-note"
   (pr-str
    '{:doc      "a note beside a person"
      :presents :person
      :title    "Note"
      :order    90
      :props    {:object {:type :object :required true}}
      :translators [{:from :entity :gesture :describe :command [:inspect :object]}]
      :layout   [:router {:routes [["/note" "show-ui"]]}]})})

(def ^:private scoped-document
  "A document that draws those views each way a view is drawn: placed in the
  layout, found by an :object-view, as a list's items, in an inspector."
  (pr-str
   '{:ui/title "Scoped"
     :ui/state {:who "ada"}
     :ui/sources {:people {:query [:find ?p ?b :where [?p :person/born ?b]]}}
     :ui/commands {:pick {:doc "Show whom they know" :args [[:who :person]] :do [[:set :who :who]]}}
     :ui/translators [{:from :person :gesture :select :command [:pick :object]}]
     :ui/layout [:stack
                 [:table {:source :people}]
                 [:person-known {:object "ada"}]
                 [:person-around {:object "ada"}]
                 [:object-view {:object [:state :who] :view "person-known"}]
                 [:list {:source :people :view "person-known"}]
                 [:inspector {:slot :who}]
                 [:person-note {:object "ada"}]]}))

(defn scoped
  "The document of the tests of scoping, and the composites it is drawn with."
  []
  {:document {"name" "scoped" "source" scoped-document "state" {}}
   :components (merge (components) scoped-components)})

(defn- library [] (ui/load-library (components)))

(defn- on-the-jvm
  ([doc] (on-the-jvm doc (library)))
  ([{:strs [source state]} library]
   (-> (ui/panes {:db db :schema schema} (ui/parse source)
                 {:library library :state (into {} (for [[k v] state] [(keyword k) v]))})
       json/write-str json/read-str)))

(defn inputs
  "What the core is given: the graph, the library and the documents (with their
  states) — as the Swift tests are given it too (co.fwoar.moldable-native.fixtures)."
  ([docs] (inputs docs (components)))
  ([docs components]
   {"snapshot" {"db" (d/serializable db) "schema" schema}
    "library"  components
    "documents" docs}))

(defn trees
  "Each document's pane tree as the server makes it, by name."
  [docs]
  (into (sorted-map) (for [{:strs [name] :as doc} docs] [name (on-the-jvm doc)])))

(defn all-documents [] (documents))

(defn- in-the-core
  ([docs] (in-the-core docs (components)))
  ([docs components]
  (let [inputs (java.io.File/createTempFile "conformance" ".json")
        bundle "resources/co/fwoar/moldable_native/moldable-core.js"]
    (try
      (spit inputs (json/write-str (co.fwoar.moldable-native.conformance-test/inputs docs components)))
      (let [p   (.start (ProcessBuilder. ["node" "test/conformance.mjs" bundle (str inputs)]))
            out (slurp (.getInputStream p))
            err (slurp (.getErrorStream p))]
        (when-not (zero? (.waitFor p)) (throw (ex-info (str "node failed: " err) {})))
        (json/read-str out))
      (finally (.delete inputs))))))

(defn- applicable-in-the-core
  "What the core answers for a document's tested translators (the own document's;
  or `source`, drawn with `components`)."
  ([refs] (applicable-in-the-core refs own-document {}))
  ([refs source components] (applicable-in-the-core refs source components nil))
  ([refs source components state]
  (let [inputs (java.io.File/createTempFile "applicable" ".json")
        script (java.io.File/createTempFile "applicable" ".mjs")]
    (try
      (spit inputs (json/write-str {"snapshot" {"db" (d/serializable db) "schema" schema}
                                    "source" source "refs" refs "library" components
                                    "state" state}))
      (spit script (str "import fs from 'node:fs'; import vm from 'node:vm';\n"
                        "vm.runInThisContext(fs.readFileSync(process.argv[2], 'utf8'));\n"
                        "const i = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));\n"
                        "moldableCore.load(JSON.stringify(i.snapshot));\n"
                        "moldableCore.setLibrary(i.library);\n"
                        "process.stdout.write(i.state\n"
                        "  ? moldableCore.applicable(i.source, JSON.stringify(i.refs), JSON.stringify(i.state))\n"
                        "  : moldableCore.applicable(i.source, JSON.stringify(i.refs)));\n"))
      (let [p   (.start (ProcessBuilder. ["node" (str script) "resources/co/fwoar/moldable_native/moldable-core.js" (str inputs)]))
            out (slurp (.getInputStream p))]
        (.waitFor p)
        (json/read-str out))
      (finally (.delete inputs) (.delete script))))))

(defn scoped-tree
  "The scoped document's pane tree as the server makes it."
  []
  (let [{:keys [document components]} (scoped)]
    (on-the-jvm document (ui/load-library components))))

(defn- presentations
  "Every presentation of a pane tree ({\"object\" \"type\" …}), in the order they come."
  [pane]
  (filter #(and (map? %) (contains? % "object") (contains? % "type"))
          (tree-seq coll? #(if (map? %) (vals %) %) pane)))

(deftest a-views-own-table-is-in-the-cores-pane-tree-too
  (g/adapt! objects/adapter)
  (let [{:keys [document components]} (scoped)
        here  (on-the-jvm document (ui/load-library components))
        there (get (in-the-core [document] components) "scoped")
        kids  (get-in here ["root" "children"])]
    (is (some? (get here "root")))
    (is (empty? (get here "problems")))
    (is (= here there) "the core's tree is the server's: the table, and each presentation's views")
    (testing "the table holds the views' commands and translators"
      (is (= "Wave at them" (get-in here ["table" "commands" "person-known.wave" "doc"])))
      (is (= [["person-known" ["person-known.wave" "object"]] ["person-known" ["inspect" "object"]]
              ["person-around" ["inspect" "object"]] ["person-note" ["inspect" "object"]]]
             (sort-by (comp {"person-known" 0 "person-around" 1 "person-note" 2} first)
                      (for [t (get-in here ["table" "translators"]) :when (get t "view")]
                        [(get t "view") (get t "command")])))))
    (testing "a presentation says the views it is drawn inside, however the view came to be drawn"
      (is (every? #(nil? (get % "views")) (presentations (nth kids 0))) "the document's own table: none")
      (is (= #{["person-known"]} (set (map #(get % "views") (presentations (nth kids 1))))) "placed in the layout")
      (is (= #{["person-known" "person-around"]} (set (map #(get % "views") (presentations (nth kids 2)))))
          "a view that is all of another's drawing: the inner first")
      (is (= #{["person-known"]} (set (map #(get % "views") (presentations (get (nth kids 3) "pane"))))) "found by an :object-view")
      (is (= #{["person-known"]} (set (mapcat #(map (fn [p] (get p "views")) (presentations (get % "pane")))
                                              (get (nth kids 4) "items"))))
          "a list's items by the view")
      (is (every? #(nil? (get-in % ["item" "views"])) (get (nth kids 4) "items")) "the item itself is the list's")
      (is (some #(= ["person-known"] (get % "views"))
                (presentations (:pane (ui/view-drawing {:db db :schema schema} (ui/parse (get document "source"))
                                                       {:library (ui/load-library components) :state {} :form :pane}
                                                       "ada" "person-known" nil))))
          "in an inspector's tab, made when it is chosen"))
    (testing "a view that is all one invisible component: its pane says the view it is of, the same from the core as from the server"
      ;; no component of the framework's is an HTML island any more (ticket:2240f78f made
      ;; :grid a gadget, ticket:50b2307d gave the behaviours' marks panes): an application's
      ;; islands say their scope in their markup, which the wiki's own conformance test holds
      (is (= "person-note" (get (nth kids 6) "of")))
      (is (nil? (get (nth kids 6) "html")) "nothing a port has no script to read")
      (is (= (nth kids 6) (get-in there ["root" "children" 6]))))
    (testing "a gadget in the view names the view's own command"
      (is (= ["person-known.wave" "ada"] (get-in (nth kids 1) ["children" 1 "gadget" "activate"]))))
    (testing "drawn as HTML the same views are said on the elements, as the browser reads them"
      (let [html (:html (ui/render {:db db :schema schema} (ui/parse scoped-document) {:library (ui/load-library components)}))]
        (is (re-find #"<div data-presents=\"[^\"]*\" data-scope=\"person-known\" class=\"ui-stack\">" html))
        (is (re-find #"<div data-presents=\"[^\"]*\" data-scope=\"person-known person-around\" class=\"ui-stack\">" html))))
    (testing "the views' tested translators are answered as the server answers them"
      (let [refs ["ada" "grace" "london"]
            ours (-> (ui/applicable {:db db :schema schema} (ui/parse scoped-document) refs (ui/load-library components))
                     json/write-str json/read-str)]
        (is (= [{"ada" true "grace" true}] (vals ours)) "the people, not the place")
        (is (= ours (applicable-in-the-core refs scoped-document components)))))
    (testing "a view's command that asks about the object it is given (ticket:3d1df84d)"
      (is (= {"tested" true "about" "who"}
             (select-keys (get-in here ["table" "commands" "person-known.call"]) ["tested" "about"])))
      (is (= ["person-known.call" "ada"] (get-in (nth kids 1) ["children" 3 "gadget" "activate"]))
          "its button gives it the object the view presents")
      (is (= {"commands" {"person-known.call" {"ada" true}}} (get here "tested"))
          "the drawing comes with the answer for what its slot holds: Ada knows somebody")
      (is (= (get here "tested") (get there "tested")) "the core's the same")
      (let [refs ["ada" "grace" "london"]
            ours (-> (ui/applicable {:db db :schema schema} (ui/parse scoped-document) refs (ui/load-library components) {})
                     json/write-str json/read-str)]
        (is (= {"person-known.call" {"ada" true}} (get ours "commands")) "asked of the objects on the page: not Grace, not the place")
        (is (= ours (applicable-in-the-core refs scoped-document components {"who" "grace"}))
            "and the core answers as the server does")))))

(deftest what-provides-live-data-says-its-name-and-what-follows-it-says-whose
  (g/adapt! objects/adapter)
  (let [tree  (on-the-jvm {"source" live-document "state" {}})
        panes (->> (tree-seq coll? #(if (map? %) (vals %) %) (get tree "root"))
                   (filter #(and (map? %) (get % "tag")))
                   (into {} (map (juxt #(get % "tag") identity))))]
    (is (= "route/current" (get-in panes ["router" "live"])) "the router's :current")
    (is (= "commands/toolbar" (get-in panes ["commands" "live"])) "the commands' :toolbar")
    (is (= {"live" "scroll/reading" "ids" ["1815" "1906"]}
           (select-keys (panes "scroll-observer") ["live" "ids"]))
        "the scroll observer's :reading, and the ids it watches")
    (is (every? #(nil? (get % "html")) (map panes ["router" "commands" "scroll-observer"]))
        "none is an island: a port has no script to read a mark")
    (is (= "route/current" (get-in panes ["links" "follows"])) "a follower whose rows are marked")
    (is (= {"follows" "commands/toolbar" "rows" "toolbar"} (select-keys (panes "toolbar") ["follows" "rows"]))
        "a follower drawn from the rows says the kind: a port makes its platform's toolbar of them")
    (is (nil? (get (panes "toolbar") "html")) "and nothing is drawn in its place")))

(defn- views-in-the-core
  "Views asked for apart ([{\"name\" \"data\" \"state\" \"ref\" \"view\"}]), each made by
  the core from its data -> {name pane}. The core is loaded with an **empty** graph and
  no library: what it makes, it makes from the data alone."
  [views]
  (let [inputs (java.io.File/createTempFile "conformance-views" ".json")
        bundle "resources/co/fwoar/moldable_native/moldable-core.js"]
    (try
      (spit inputs (json/write-str {"snapshot" {"db" (d/serializable (d/empty-db (:schema db))) "schema" {}}
                                    "library" {} "documents" [] "views" views}))
      (let [p   (.start (ProcessBuilder. ["node" "test/conformance.mjs" bundle (str inputs)]))
            out (slurp (.getInputStream p))
            err (slurp (.getErrorStream p))]
        (when-not (zero? (.waitFor p)) (throw (ex-info (str "node failed: " err) {})))
        (into {} (for [[k v] (json/read-str out) :when (.startsWith ^String k "view:")] [(subs k 5) v])))
      (finally (.delete inputs)))))

;; ticket:c9519085 — an inspector works out only the view it shows; a port asks the server
;; for another's data (POST /api/ui-view) and the core makes its pane: the server's own.
(deftest the-core-makes-a-view-from-its-data
  (g/adapt! objects/adapter)
  (let [doc     (ui/parse own-document)
        lib     (library)
        snap    {:db db :schema schema}
        opts    {:library lib :state {} :form :pane}
        tags    (map #(get % "tag") (get-in (on-the-jvm {"source" own-document "state" {}})
                                            ["root" "children" 22 "inspecting" "views"]))
        here    (into {} (for [tag tags]
                           [tag (-> (ui/view-drawing snap doc opts "ada" tag nil) :pane json/write-str json/read-str)]))
        asked   (vec (for [tag tags
                           :let [rec (recording/recording snap {})]]
                       (do (ui/view-drawing (:snapshot rec) doc (merge (:given rec) opts) "ada" tag nil)
                           {"name" tag "ref" "ada" "view" tag "state" {}
                            "data" (assoc (recording/data rec) "source" own-document
                                          "frame" {"library" (components) "schema" schema})})))
        there   (views-in-the-core asked)]
    (is (>= (count tags) 2) "the inspected person has more than one view")
    (is (every? #(map? (get % "pane")) (vals here)))
    (doseq [tag tags]
      (testing tag
        (is (= (get here tag) (get there tag)))))
    (is (nil? (get (views-in-the-core [(assoc (first asked) "name" "none" "view" "no-such-view")]) "none"))
        "a view the object has not: nothing")))

(defn- pending-in-the-core
  "What the core does for the views its own tree leaves pending, as a port drives it
  (test/pending.mjs) -> [{\"entry\" \"asked\" \"made\" \"again\" \"drawn\"} ...].
  `answers` is what the store answers each, by the view's tag."
  [doc drawn answers]
  (let [inputs (java.io.File/createTempFile "conformance-pending" ".json")
        bundle "resources/co/fwoar/moldable_native/moldable-core.js"]
    (try
      (spit inputs (json/write-str {"snapshot" {"db" (d/serializable db) "schema" schema}
                                    "library" (components) "document" doc "drawn" drawn "answers" answers}))
      (let [p   (.start (ProcessBuilder. ["node" "test/pending.mjs" bundle (str inputs)]))
            out (slurp (.getInputStream p))
            err (slurp (.getErrorStream p))]
        (when-not (zero? (.waitFor p)) (throw (ex-info (str "node failed: " err) {})))
        (json/read-str out))
      (finally (.delete inputs)))))

;; ticket:aec13c06 — a pane tree carries the view an inspector shows, and of the others what
;; to ask for; the core asks the store for one, or makes it from the copy
(deftest the-core-asks-for-a-view-left-pending
  (g/adapt! objects/adapter)
  (let [source  "{:ui/title \"I\" :ui/state {:who \"ada\"} :ui/layout [:inspector {:slot :who}]}"
        lib     (library)
        snap    {:db db :schema schema}
        own     {"name" "own" "source" source "state" {}}
        views   (fn [opts] (-> (ui/panes snap (ui/parse source) (merge {:library lib :state {}} opts))
                               json/write-str json/read-str
                               (get-in ["root" "inspecting" "views"])))
        every   (into {} (map (juxt #(get % "tag") identity)) (views {:every-view? true}))
        answers (into {} (for [tag (keys every)
                               :let [rec (recording/recording snap {})]]
                           (do (ui/view-drawing (:snapshot rec) (ui/parse source)
                                                (merge (:given rec) {:library lib :state {} :form :pane}) "ada" tag nil)
                               [tag (assoc (recording/data rec) "source" source "stamp" "s1"
                                           "frame" {"library" (components) "schema" schema})])))
        online  (pending-in-the-core own {"name" "own" "state" {} "basis" "b1"} answers)
        offline (pending-in-the-core own {"name" "own" "state" {} "basis" "b1" "offline" true "source" source} {})]
    (is (= (map #(get % "pending") (rest (views {}))) (map #(get-in % ["entry" "pending"]) online))
        "the core's tree leaves the same views pending as the server's")
    (is (seq online))
    (doseq [[{:strs [entry asked made again]} i] (map vector online (range))
            :let [tag (get entry "tag")]]
      (testing (str tag ", from the store")
        (is (= {"request" {"path" "/api/ui-view"
                           "body" (cond-> {"name" "own" "state" {} "object" "ada" "view" tag "form" "pane"}
                                    (pos? i) (assoc "have" "s1"))}}
               asked)
            "asked for by the UI, its state, the object and the view; with the library held, once one is")
        (is (= (every tag) (get made "view")) "its pane is the one a tree with every view has")
        (is (every? string? (get made "objects")))
        (is (= made again) "and it is kept: asked for again, it is at hand")))
    (doseq [{:strs [entry asked drawn]} offline
            :let [tag (get entry "tag")]]
      (testing (str tag ", from the copy")
        (is (= {"draw" true} asked) "a UI drawn from the copy asks the store nothing")
        (is (= (every tag) (get drawn "view")))))
    (testing "with no basis nothing says when a view is no longer true: it is not kept"
      (is (every? #(get-in % ["again" "request"]) (pending-in-the-core own {"name" "own" "state" {}} answers))))
    (testing "a view the store drew itself is its pane as it is"
      (is (= [{"view" {"tag" "t" "pane" {"tag" "text"}} "objects" []}]
             (distinct (map #(get % "made")
                            (pending-in-the-core own {"name" "own" "state" {}}
                                                 (update-vals answers (constantly {"view" {"tag" "t" "pane" {"tag" "text"}}}))))))))))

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
    (testing "the moves an object may make are buttons' panes, the core's as the server's"
      (let [moves (fn [n] (->> (tree-seq coll? seq (get-in there [n "root"])) (filter #(and (map? %) (= "moves" (get % "tag")))) first))]
        (is (= [["change" "ada" ":person/born" 1815 1816] ["move" "ada" ":person/born" 1815 1814 ":object/title"]]
               (map #(get-in % ["gadget" "activate"]) (get (moves "moves") "children"))))
        (is (= ["Later" "1814…"] (map #(get-in % ["gadget" "label"]) (get (moves "moves") "children"))))
        (is (= [["change" "grace" ":person/born" 1906 1815]]
               (map #(get-in % ["gadget" "activate"]) (get (moves "moves-grace") "children"))))))
    (testing "the trees are not trivially equal: the own document has native panes with rows"
      (let [root (get-in there ["own" "root"])]
        (is (= ["heading" "text" "row" "stat" "value" "button" "choose" "markdown" "region" "tabs" "details" "object-view"
                "list" "tiles" "object-view" "object-view" "table" "list" "table" "grid" "edit" "import" "inspector" "edit" "acceptor"]
               (map #(get % "tag") (get root "children"))))
        (testing "items by a view of their type, a value by a view of its type, and lazy tabs"
          (let [[viewed tiles year misfit table years fixed grid edit import lazy held] (drop 12 (get root "children"))
                tabbed (nth (get-in there ["own-tab" "root" "children"]) 22)]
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
            (testing "how the table stands is the slot's: its rows in that order, no more than are shown, a gadget a heading"
              (let [sorted (nth (get-in there ["own-sorted" "root" "children"]) 16)]
                (is (= {"column" 1 "desc" true "shown" 2 "total" 2} (dissoc (get table "order") "heads"))
                    "the slot empty: by its last column, a column of numbers from the largest")
                (is (= [1906 1815] (map second (get table "rows"))))
                (is (= ["set-slot" "order" "=1 asc"] (get-in table ["order" "heads" 1 "activate"])))
                (is (= [1906] (map second (get sorted "rows"))) "\"=1 desc 1\": the latest, and one row")
                (is (= {"column" 1 "desc" true "shown" 1 "total" 2} (select-keys (get sorted "order") ["column" "desc" "shown" "total"])))
                (is (= ["set-slot" "order" "=1 desc 101"] (get-in sorted ["order" "more" "activate"])))))
            (testing "plain values by a view of their type: a list's items, a table's column"
              (is (= [1815 1906] (sort (map #(get-in % ["item" "text"]) (get years "items")))))
              (is (every? #(= "year-people" (get % "view")) (get years "items")))
              (is (every? #(= "list" (get-in % ["pane" "tag"])) (get years "items")))
              (is (every? #(= "year-people" (get-in % [1 "view"])) (get fixed "rows")))
              (is (every? #(= {"type" "year" "value" true} (select-keys (get % 1) ["type" "value"])) (get fixed "rows"))
                  "the cell is the value's presentation still")
              (is (every? #(seq (get-in % [1 "pane" "items"])) (get fixed "rows")) "the view's query was given the value"))
            (testing "a table with views and no slot stands as it is drawn, with nothing to change it"
              (is (= {"column" 1 "desc" true "shown" 2 "total" 2} (get fixed "order")))
              (is (= [1906 1815] (map #(get-in % [1 "text"]) (get fixed "rows"))))
              (is (= (get fixed "rows") (get (nth (get-in there ["own-sorted" "root" "children"]) 18) "rows"))
                  "whatever another table's slot holds"))
            (testing "rows to edit and a file to import are gadgets, not HTML"
              (is (= {"class" "grid" "live" "rows/value" "value" "[[\"lace\" 1815] [\"moth\"]]"
                      "columns" [{"name" "word"} {"name" "year" "edn" true}] "rows" [["lace" "1815"] ["moth" ""]]}
                     (get grid "gadget")))
              (is (= true (get import "unsupported")) "nothing in the core reads files")
              (is (not-any? #(contains? % "html") [grid import])))
            (testing "a value edited in place: the name its view's gadget holds it under, and the command a new one runs"
              (is (= {"edits" "held/value" "changed" ["set-slot" "word"] "label" "Word"}
                     (select-keys edit ["edits" "changed" "label" "value" "html"])))
              (is (= {"class" "text-field" "live" "held/value" "value" ""} (get-in edit ["children" 0 "gadget"]))))
            (testing "one whose value a source holds: what the query finds, and the command given it before the new value"
              (is (= {"edits" "year/value" "changed" ["change" "ada" ":person/born" {"value" "1815"}] "label" "Born" "value" "1815"}
                     (select-keys held ["edits" "changed" "label" "value" "html"])))
              (is (= {"class" "text-field" "live" "year/value" "value" "1815"} (get-in held ["children" 0 "gadget"])))
              (is (= ["change" "grace" ":person/born" {"value" "1906"}]
                     (get (nth (get-in there ["own-grace" "root" "children"]) 23) "changed"))))
            (testing "a value asked for: the name the files view's gadget holds the names under, drawn natively"
              (let [acceptor (last (get root "children"))]
                (is (= {"accepts" "chosen/value" "kind" "files" "label" "Files"}
                       (select-keys acceptor ["accepts" "kind" "label" "html"])))
                (is (= {"class" "files" "label" "Drop files here" "button" "Choose files…"
                        "live" "chosen/value" "list" "chosen/files" "said" "chosen/said"}
                       (get-in acceptor ["children" 0 "gadget"])))
                (is (not (contains? (get-in acceptor ["children" 0]) "html")))))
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

(defn- accepting-in-the-core
  "The sheet the core makes for a signature (`specs`, called `doc`), given the
  document the command is run in (`source`, or nil)."
  [specs doc source]
  (let [inputs (java.io.File/createTempFile "accepting" ".json")
        script (java.io.File/createTempFile "accepting" ".mjs")]
    (try
      (spit inputs (json/write-str {"snapshot" {"db" (d/serializable db) "schema" schema}
                                    "library" (components) "specs" specs "doc" doc "source" source}))
      (spit script (str "import fs from 'node:fs'; import vm from 'node:vm';\n"
                        "vm.runInThisContext(fs.readFileSync(process.argv[2], 'utf8'));\n"
                        "const i = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));\n"
                        "moldableCore.load(JSON.stringify(i.snapshot));\n"
                        "moldableCore.setLibrary(i.library);\n"
                        "process.stdout.write(moldableCore.acceptPanes('', '{}', JSON.stringify(i.specs), i.doc, i.source));\n"))
      (let [p   (.start (ProcessBuilder. ["node" (str script) "resources/co/fwoar/moldable_native/moldable-core.js" (str inputs)]))
            out (slurp (.getInputStream p))]
        (.waitFor p)
        (json/read-str out))
      (finally (.delete inputs) (.delete script)))))

(deftest the-cores-sheet-is-told-the-documents-types
  ;; ticket:7b892900: offline, the core was given the signature only, so a type only
  ;; the document declares was not asked for by its supertype's accepting view
  (g/adapt! objects/adapter)
  (let [source (pr-str '{:ui/title "Ports" :ui/types {:port {:isa :place}} :ui/layout [:stack]})
        specs  [["to" "port"]]
        here   (fn [types]
                 (-> (ui/accept-panes {:db db :schema schema} (library) "" {}
                                      (cond-> {:specs specs :doc "Sail"} types (assoc :types types)))
                     json/write-str json/read-str))
        class  #(get-in % ["root" "children" 0 "gadget" "class"])
        told   (accepting-in-the-core specs "Sail" source)
        untold (accepting-in-the-core specs "Sail" nil)]
    (is (= "option-pane" (class told)) "the view that accepts a place asks for a port: a menu of the places")
    (is (= {"to" "arg-0.chosen/value"} (get told "args")))
    (is (= (here {:ui/types {:port {:isa :place}}}) told) "as the server makes it for the document a request names")
    (is (not= "option-pane" (class untold)) "without the document: a field, the type unknown")
    (is (= (here nil) untold))
    (is (= untold (accepting-in-the-core specs "Sail" "{:ui/title \"no types\" :ui/layout [:stack]}"))
        "a document that declares none changes nothing")
    (is (= untold (accepting-in-the-core specs "Sail" "{:not a document"))
        "one that does not read is as none")))

(defn- clears-in-the-core
  "What the core says of a view that accepted its command is cleared, for each case
  ([outcome clears held])."
  [cases]
  (let [inputs (java.io.File/createTempFile "clears" ".json")
        script (java.io.File/createTempFile "clears" ".mjs")]
    (try
      (spit inputs (json/write-str cases))
      (spit script (str "import fs from 'node:fs'; import vm from 'node:vm';\n"
                        "vm.runInThisContext(fs.readFileSync(process.argv[2], 'utf8'));\n"
                        "const cases = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));\n"
                        "process.stdout.write(JSON.stringify(cases.map(([o, c, h]) => JSON.parse(moldableCore.acceptedClears(o, JSON.stringify(c), JSON.stringify(h))))));\n"))
      (let [p   (.start (ProcessBuilder. ["node" (str script) "resources/co/fwoar/moldable_native/moldable-core.js" (str inputs)]))
            out (slurp (.getInputStream p))]
        (.waitFor p)
        (json/read-str out))
      (finally (.delete inputs) (.delete script)))))

(deftest what-an-accepting-view-clears-is-the-cores-decision-as-the-browsers
  ;; facts#edff91d5: cleared when shown afresh and when its command is done, never else;
  ;; the browser asks co.fwoar.moldable.interact the same
  (let [clears ["chosen/value" "name/value" "note/value"]
        held   {"chosen/value" ["a.txt" "b.txt"]}
        cases  [["done" clears held] ["shown" clears {}] ["not done" clears held] ["refused" clears held]
                ["done" ["name/value" "name/value"] {"other/value" ["x"]}]]
        here   (mapv #(apply interact/accepted-clears %) cases)]
    (is (= {"release" {"chosen/value" ["a.txt" "b.txt"]} "clear" ["name/value" "note/value"]} (first here)))
    (is (= {"release" {} "clear" clears} (second here)) "shown afresh: every field emptied")
    (is (= [{"release" {} "clear" []} {"release" {} "clear" []}] (subvec here 2 4)) "not done: nothing")
    (is (= {"release" {} "clear" ["name/value"]} (peek here)) "only the view's own, once each")
    (is (= here (clears-in-the-core cases)) "the core says what the framework says")))

(defn- underneath-in-the-core
  "What the core says a port does with a newer drawing of what it shows, for each case."
  [cases]
  (let [inputs (java.io.File/createTempFile "underneath" ".json")
        script (java.io.File/createTempFile "underneath" ".mjs")]
    (try
      (spit inputs (json/write-str cases))
      (spit script (str "import fs from 'node:fs'; import vm from 'node:vm';\n"
                        "vm.runInThisContext(fs.readFileSync(process.argv[2], 'utf8'));\n"
                        "const cases = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));\n"
                        "process.stdout.write(JSON.stringify(cases.map((c) => JSON.parse(moldableCore.underneath(JSON.stringify(c))))));\n"))
      (let [p   (.start (ProcessBuilder. ["node" (str script) "resources/co/fwoar/moldable_native/moldable-core.js" (str inputs)]))
            out (slurp (.getInputStream p))]
        (.waitFor p)
        (json/read-str out))
      (finally (.delete inputs) (.delete script)))))

(deftest what-a-drawing-come-underneath-does-is-the-cores-decision-as-the-browsers
  ;; facts#8d71877c: what is shown is kept, and said to have changed, with a reload
  (let [cases [{"shown" true "whole" true "same" true}
               {"shown" true "whole" true "same" false}
               {"shown" true "whole" true}
               {"shown" false "whole" true "same" false}
               {"shown" true "whole" false "same" false}
               ;; facts#fb0046ce: the rebuild a write of the session's own began
               {"shown" true "whole" true "same" false "own" true}
               {"shown" true "whole" true "same" true "own" true}]
        here  (mapv interact/underneath cases)
        core  (underneath-in-the-core cases)]
    (is (= ["keep" "note" "note" "draw" "draw" "draw" "keep"] here)
        "the same drawing kept; another noted, not drawn; nothing whole shown yet drawn; the session's own drawn")
    (is (= here (mapv #(get % "do") core)) "the core says what the framework says")
    (is (= (merge {"do" "note"} interact/changed-note) (second core)) "a note says what and names the command")
    (is (= "reload" (get interact/changed-note "command")))
    (is (contains? (get (ui/table {:ui/title "t" :ui/layout [:stack]}) "commands") "reload")
        "the command the note names is in every table")))

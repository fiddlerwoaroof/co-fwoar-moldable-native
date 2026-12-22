(ns co.fwoar.moldable-native.designer-test
  "The designer a native port shows (ticket:6c6427bb), against a store that is the
  framework's own application over an empty project: opened from its address, a node
  selected, a property set through the command its pane names, undone, saved."
  (:require [clojure.data.json :as json]
            [clojure.java.io :as io]
            [clojure.test :refer [deftest is testing]]
            [co.fwoar.moldable.app :as app]
            [co.fwoar.moldable-native.designer :as designer]
            [co.fwoar.moldable-native.loop :as loop]))

(defn- server []
  (let [root (.toFile (java.nio.file.Files/createTempDirectory "designer" (make-array java.nio.file.attribute.FileAttribute 0)))
        h    (app/handler root {:auth? false})]
    {:root root
     :ask  (fn [method uri body]
             (let [{:keys [status body]} (h (cond-> {:request-method method :uri uri} body (assoc :body (json/write-str body))))]
               (if (= 200 status) {"answer" (json/read-str body)} {"failed" (str status) "status" status})))}))

(defn- step
  "A command run and everything it leaves done, as a port does it -> the state, the effects
  that were not posts under :left."
  [{:keys [ask]} state command]
  (let [{:strs [effects] state "state"} (designer/step state command)]
    (reduce (fn [state [effect path body reply :as all]]
              (if (= "post" effect)
                (step {:ask ask} state (conj reply (dissoc (ask :post path body) "status")))
                (vary-meta state update :left (fnil conj []) all)))
            state effects)))

(defn- run
  "A command run through the loop, in the designer's mode, as a gadget or the bar runs it."
  [server state command]
  (let [{:strs [mode]} (designer/shown state)
        table (loop/in-mode {} mode)
        out   (loop/run-in-mode table command {} {} (loop/mode-tested {} mode) mode)]
    (if-not (get out "effects")
      (vary-meta state assoc :refused out)
      (let [state (assoc state "frame" (get out "state"))]
        (reduce (fn [state effect] (step server state effect)) state (get out "effects"))))))

(defn- open [{:keys [ask] :as server} address]
  (let [{:strs [reads] :as opening} (designer/opening address)]
    (step server (designer/opened opening (into {} (for [[k path] reads] [k (get (ask :get path nil) "answer")]))) ["open"])))

(defn- field [state name]
  (let [{:strs [fields common]} (get (designer/shown state) "properties")]
    (first (filter #(= name (get % "name")) (concat fields common)))))

;; ------------------------------------------------------- the Swift package's fixture

(def ^:private designed
  "{:ui/title \"People and places\" :ui/state {:who nil} :ui/sources {:all {:query [:find ?e :where [?e :object/id]]}} :ui/layout [:stack [:heading {:level 2} \"Everyone\"] [:row {:ratio [2 1]} [:section {:title \"Notes\"} [:text \"One line of text.\" \"And another.\"]] [:list {:source :all}]] [:edit {:value \"a note\" :command [:set-slot :who] :label \"Note\"}] [:object-view {:object [:state :who]}] [:stack]]}")

(defn recorded
  "What a designer asked of a server and was answered, for the Swift package's tests
  (Fixtures/designer.json): opened on a document, the heading's level set, saved; the
  heading dragged to after the row, and a text dragged from the palette to the top; a
  source changed, a slot added, the text replaced, and text that is no document ->
  {\"reads\" {path answer} \"posts\" [[path commands answer] ...]}."
  []
  (let [{:keys [ask]} (server)
        said  (atom {"reads" {} "posts" []})
        used  #{":stack" ":heading" ":row" ":section" ":text" ":list" ":edit" ":object-view"}
        ask'  (fn [method uri body]
                (let [out  (ask method uri body)
                      note (cond-> (get out "answer")
                             (= uri "/api/ui") (-> (select-keys ["components"])
                                                   (update "components" (fn [cs] (filterv #(used (get % "tag")) cs))))
                             (= uri "/api/ui/page") (select-keys ["source"]))]
                  (if (= :get method)
                    (swap! said assoc-in ["reads" uri] note)
                    (swap! said update "posts" conj [uri (get body "commands") note]))
                  (assoc out "answer" note)))
        _     (ask :post "/api/ui-save" {"name" "page" "source" designed})
        its   {:ask ask'}
        state (open its "/ui/page?design=1")
        on    (run its state ["design-select" "0"])]
    (run its (run its on ["design-set-prop" "level" {"value" "3"}]) ["designer-save"])
    (doseq [[held parent index] [[{"move" "0"} "" 2] [{"add" "text"} "" 0]]]
      (let [held (step its state ["drag" held])
            drop (some #(when (= [parent index] [(get % "parent") (get % "index")]) (get % "command"))
                       (get-in (designer/shown held) ["outline" "gadget" "drops"]))]
        (run its (step its held ["drag-end"]) drop)))
    (run its (run its state ["design-source" "all"])
         ["design-source-apply" {"value" "all"} {"value" "[:find ?e :where [?e :object/ident]]"} {"value" ""}])
    (run its state ["design-slot-add" {"value" "where"}])
    (run its state ["design-edn-apply" {"value" "{:ui/title \"Q\" :ui/layout [:stack [:text \"q\"]]}"}])
    (run its state ["design-edn-apply" {"value" "{:ui/title"}])
    @said))

(deftest opened-from-its-address
  (is (= {"name" "view:wine-card" "params" {"design" "1" "object" "a b"}
          "reads" {"session" "/api/session" "components" "/api/ui" "saved" "/api/ui/view:wine-card"
                   "models" "/api/models"}}
         (designer/opening "/ui/view:wine-card?design=1&object=a%20b")))
  (is (nil? (designer/opening "/ui")))
  (is (nil? (designer/opening "/Some-page"))))

(deftest a-document-designed-and-saved
  (let [{:keys [root ask] :as server} (server)
        file  (io/file root "ui" "page.edn")
        _     (ask :post "/api/ui-save" {"name" "page" "source" "{:ui/title \"P\" :ui/layout [:stack [:heading {:level 2} \"Hello\"] [:text \"one\" \"two\"]]}"})
        state (open server "/ui/page?design=1")
        shown (designer/shown state)]
    (testing "as it opens: its outline, nothing selected, nothing to save"
      (is (= ["page" "UI" false false nil] (map shown ["title" "subtitle" "edited" "amiss" "selected"])))
      (is (= {"class" "outline" "value-changed" ["design-select"]
              "rows" [{"id" "" "title" "stack" "symbol" "rectangle.split.2x1"
                       "children" [{"id" "0" "title" "heading" "detail" "Hello" "symbol" "textformat" "drag" {"move" "0"}}
                                   {"id" "1" "title" "text" "detail" "one" "symbol" "textformat" "drag" {"move" "1"}}]}]}
             (get-in shown ["outline" "gadget"])))
      (is (= [nil []] [(get shown "properties") (get-in shown ["problems" "problems"])]))
      (is (= ["designer-undo" "designer-redo" "design-ask" "designer-hide-properties" "designer-show-properties" "designer-save"]
             (map first (loop/toolbar (loop/in-mode {} (get shown "mode")))))
          "its bar, from its table")
      (is (= {"designer-hide-properties" true} (get-in shown ["mode" "holds"]))))
    (testing "a component placed, then taken away"
      (let [menus (get-in shown ["palette" "menus"])
            place (some #(when (= "divider" (get % "label")) (get % "activate")) (mapcat #(get % "items") menus))
            tags  (fn [state] (map #(get % "title") (get-in (designer/shown state) ["outline" "gadget" "rows" 0 "children"])))]
        (is (= ["container" "view"] (map #(get % "label") (take 2 menus))))
        (is (false? (get-in shown ["palette" "remove" "enabled"])) "nothing is selected to be taken away")
        (let [more (run server state (or place ["design-add" "text"]))]
          (is (= 3 (count (tags more))))
          (is (= [2] (get (designer/shown more) "selected")) "what was placed is selected")
          (is (true? (get-in (designer/shown more) ["palette" "remove" "enabled"])))
          (is (= (tags state) (tags (run server more (get-in (designer/shown more) ["palette" "remove" "activate"]))))))))
    (testing "dragged in the outline, and from the palette: let go, the browser's command, undone as any edit"
      (let [held   (step server state ["drag" {"move" "1"}])
            drops  (get-in (designer/shown held) ["outline" "gadget" "drops"])
            first' (some #(when (= ["" 0] [(get % "parent") (get % "index")]) (get % "command")) drops)
            tags   (fn [state] (map #(get % "title") (get-in (designer/shown state) ["outline" "gadget" "rows" 0 "children"])))]
        (is (= ["design-edit" ["move-node" [1] [] 0]] first'))
        (is (not-any? #(= ["" 1] [(get % "parent") (get % "index")]) drops) "where it is already is no place")
        (let [moved (run server (step server held ["drag-end"]) first')]
          (is (nil? (get-in (designer/shown moved) ["outline" "gadget" "drops"])) "let go: nothing is held")
          (is (= ["text" "heading"] (tags moved)))
          (is (true? (get (designer/shown moved) "edited")))
          (is (= ["heading" "text"] (tags (run server moved ["designer-undo"])))))
        (let [item  (first (mapcat #(get % "items") (get-in (designer/shown state) ["palette" "menus"])))
              held  (step server state ["drag" (get item "drag")])
              into' (some #(when (= ["" 1] [(get % "parent") (get % "index")]) (get % "command"))
                          (get-in (designer/shown held) ["outline" "gadget" "drops"]))
              added (run server (step server held ["drag-end"]) into')]
          (is (= {"add" (get-in item ["activate" 1])} (get item "drag")))
          (is (= ["heading" (get-in item ["activate" 1]) "text"] (tags added)) "placed where it was let go"))))
    (testing "the canvas: a tree whose nodes say where they are, and no command of it in force"
      (let [c (designer/canvas state)]
        (is (= [{} ["heading" [0]]] [(get c "table") ((juxt #(get % "tag") #(get % "path")) (get-in c ["root" "children" 0]))]))))
    (testing "a command that does not apply is not run"
      (is (= "designer-save" (get-in (meta (run server state ["designer-save"])) [:refused "disabled" "command"]))))
    (is (= ["stack" []] [(get-in (designer/shown (run server state ["design-select" ""])) ["properties" "title"])
                         (get (designer/shown (run server state ["design-select" ""])) "selected")])
        "the root's path is the empty text")
    (let [on    (run server state ["design-select" "0"])
          level (field on "level")]
      (testing "a node selected: its properties, each a pane that names the command"
        (is (= ["heading" [0]] [(get-in (designer/shown on) ["properties" "title"]) (get (designer/shown on) "selected")]))
        (is (= [true ["design-set-prop" "level"] "property-level/value" "2"]
               [(get level "set") (get-in level ["pane" "changed"]) (get-in level ["pane" "edits"])
                (get-in level ["pane" "children" 0 "gadget" "value"])]))
        (is (= ["id" "class"] (sort-by {"id" 0 "class" 1} (map #(get % "name") (get-in (designer/shown on) ["properties" "common"])))))
        (is (= "Hello" (get-in (field on "text") ["pane" "value"])) "a text component's text is the first"))
      (let [set   (run server on (conj (get-in level ["pane" "changed"]) {"value" "3"}))
            shown (designer/shown set)]
        (testing "set: an edit, to undo and to save"
          (is (= "3" (get-in (field set "level") ["pane" "value"])))
          (is (true? (get shown "edited")))
          (is (= "UI" (get shown "subtitle")) "that it has changes is the window's mark")
          (is (= {"designer-undo" true "designer-save" true "designer-hide-properties" true} (get-in shown ["mode" "holds"])))
          (is (= [0] (get shown "selected")) "and the node is still the one selected"))
        (testing "undone and done again"
          (let [back (run server set ["designer-undo"])]
            (is (= "2" (get-in (field back "level") ["pane" "value"])))
            (is (false? (get (designer/shown back) "edited")))
            (is (= "3" (get-in (field (run server back ["designer-redo"]) "level") ["pane" "value"])))))
        (testing "saved"
          (let [saved (run server set ["designer-save"])]
            (is (re-find #":level 3" (slurp file)))
            (is (= [false 1] (map (designer/shown saved) ["edited" "saves"])))))
        (testing "left without saving: nothing written, and the port is told it is left"
          (is (= [["navigate" nil]] (:left (meta (step server set ["leave"])))))))
      (testing "a value that does not fit: said, and the problem is listed where nothing is selected"
        (let [bad   (run server (run server on ["design-set-prop" "nope" {"value" "1"}]) ["design-select" "0"])
              shown (designer/shown bad)]
          (is (true? (get shown "amiss")) (get shown "subtitle"))))
      (testing "the properties are folded away by the bar's command, and shown"
        (let [folded (run server on ["designer-hide-properties"])]
          (is (false? (get (designer/shown folded) "right")))
          (is (get-in (designer/shown folded) ["mode" "holds" "designer-show-properties"])))))))

(deftest its-sources-state-and-text-are-panes-edited-by-the-browsers-commands
  (let [{:keys [ask] :as server} (server)
        _      (ask :post "/api/ui-save" {"name" "page" "source" "{:ui/title \"P\" :ui/state {:who nil} :ui/sources {:all {:query [:find ?e :where [?e :object/id]]}} :ui/layout [:stack [:list {:source :all}]]}"})
        state  (open server "/ui/page?design=1")
        shown  (designer/shown state)
        accept (fn [gadget] (into (vec (get gadget "activate"))
                                  (for [{:strs [value]} (get gadget "accept")] {"value" value})))]
    (testing "the tabs: the panes a port shows, one chosen by design-pane"
      (is (= ["node" ["node" "sources" "state" "edn"] ["design-pane"]]
             [(get shown "pane") (map #(get % "value") (get-in shown ["tabs" "gadget" "options"]))
              (get-in shown ["tabs" "gadget" "value-changed"])]))
      (is (= "sources" (get (designer/shown (run server state ["design-pane" "sources"])) "pane"))))
    (testing "the sources: one shown, changed by Apply with what its fields hold, another added, one removed"
      (is (= [{"id" "all" "title" "all" "symbol" "tablecells"}] (get-in shown ["sources" "list" "rows"])))
      (is (= ["design-source"] (get-in shown ["sources" "list" "value-changed"])))
      (let [on      (run server state ["design-source" "all"])
            sources (get (designer/shown on) "sources")]
        (is (= ["all" ["query" "inputs"] "Apply"] [(get sources "shown") (map #(get % "name") (get sources "fields"))
                                                   (get-in sources ["apply" "label"])]))
        (is (= ["design-source-apply" {"value" "all"} {"value" (get-in sources ["fields" 0 "gadget" "value"])} {"value" ""}]
               (accept (get sources "apply")))
            "what is not typed is given as it was drawn")
        (let [changed (run server on ["design-source-apply" {"value" "all"} {"value" "[:find ?e :where [?e :object/ident]]"} {"value" ""}])]
          (is (re-find #":object/ident" (get changed "source")))
          (is (true? (get (designer/shown changed) "edited"))))
        (let [fresh (get (designer/shown (run server on ["design-source" ""])) "sources")
              added (run server state ["design-source-apply" {"value" "two"} {"value" "[:find ?e :where [?e :object/id]]"} {"value" ""}])]
          (is (= ["Add" ["name" "query" "inputs"]] [(get-in fresh ["apply" "label"]) (map #(get % "name") (get fresh "fields"))]))
          (is (= ["all" "two"] (map #(get % "id") (get-in (designer/shown added) ["sources" "list" "rows"]))))
          (is (= ["all"] (map #(get % "id") (get-in (designer/shown (run server added (get-in (designer/shown added) ["sources" "remove" "activate"])))
                                                    ["sources" "list" "rows"])))))))
    (testing "the state: a slot's start and type set, one added and taken away, the interaction's parts as EDN"
      (let [{:strs [slots add keys]} (get shown "state")
            who (first slots)]
        (is (= ["who" ["design-slot-value" "who"] ["design-slot-type" "who"] "="]
               [(get who "slot") (get-in who ["value" "value-changed"]) (get-in who ["type" "value-changed"]) (get-in who ["type" "value"])]))
        (is (= ["commands" "translators" "types"] (map #(get % "key") keys)))
        (is (re-find #":who \"p:1\"" (get (run server state (conj (get-in who ["value" "value-changed"]) {"value" "\"p:1\""})) "source")))
        (let [more (run server state (conj (vec (get-in add ["button" "activate"])) {"value" "where"}))]
          (is (= ["who" "where"] (map #(get % "slot") (get-in (designer/shown more) ["state" "slots"]))))
          (is (= ["who"] (map #(get % "slot") (get-in (designer/shown (run server more (get-in (designer/shown more) ["state" "slots" 1 "remove" "activate"])))
                                                      ["state" "slots"])))))
        (is (re-find #":ui/commands" (get (run server state ["design-key" "commands" {"value" "{\"pick\" {:args [] :do []}}"}]) "source")))))
    (testing "the text: shown whole, taken as the document by Apply; text that is no document is said, and changes nothing"
      (let [edn (get shown "edn")]
        (is (= (get state "source") (get-in edn ["gadget" "value"])))
        (is (= ["design-edn-apply" {"value" (get state "source")}] (accept (get edn "apply"))))
        (let [taken (run server state ["design-edn-apply" {"value" "{:ui/title \"Q\" :ui/layout [:stack]}"}])]
          (is (re-find #"\"Q\"" (get taken "source")))
          (is (= (get state "source") (get (run server taken ["designer-undo"]) "source"))))
        (let [bad (run server state ["design-edn-apply" {"value" "{:ui/title"}])]
          (is (= (get state "source") (get bad "source")))
          (is (true? (get (designer/shown bad) "amiss")) (get (designer/shown bad) "status")))))))

(deftest what-draws-nothing-can-be-seen-on-the-canvas
  (let [{:keys [ask] :as server} (server)
        source "{:ui/title \"P\" :ui/state {:who nil :kind \"x\"} :ui/sources {:its {:query [:find ?o :in $ ?w :where [?w :object/links ?o]] :inputs [[:state :who]]} :any {:query [:find ?e :in $ ?w :where [?e :object/id]] :inputs [[:optional [:state :who]]]}} :ui/layout [:stack [:object-view {:object [:state :who]}] [:object-view {:object \"nobody\"}] [:stack] [:object-view {:object [:state :who] :empty \"Choose one\"}] [:text \"one\"] [:divider] [:table {:source :its}] [:table {:source :any}]]}"
        _      (ask :post "/api/ui-save" {"name" "page" "source" source})
        root   (get (designer/canvas (open server "/ui/page?design=1")) "root")
        at     (mapv #(get % "placeholder") (get root "children"))]
    (is (= {"label" "stack: nothing to show" "vacant" false} (assoc (get root "placeholder") "label" "stack: nothing to show"))
        "a container with something in it is drawn")
    (is (= {"label" "object-view: waits for who" "vacant" true} (at 0)) "it says the slot it waits for")
    (is (= [true true] [(get (at 1) "vacant") (boolean (re-find #"^object-view: .*nobody" (get (at 1) "label")))])
        "an object there is none of: what is wrong")
    (is (= {"label" "stack: empty" "vacant" true} (at 2)))
    (is (= [false false false false false] (map #(get % "vacant") (subvec at 3)))
        "what says something is drawn as it is: a text for none, a line, a table that says what it waits for")
    (is (= "table: waits for who" (get (at 6) "label")) "a slot read through a source")
    (is (= "table: nothing to show" (get (at 7) "label")) "an optional input is not waited for")))

(deftest a-new-view-and-a-store-that-does-not-answer
  (let [server (server)
        state  (open server "/ui/view:thing-view?design=1&object=x&presents=thing&first=prompt")
        shown  (designer/shown state)]
    (is (= ["thing-view" true] (map shown ["title" "edited"])) "there is none saved: it is a change already")
    (is (re-find #"^View" (get shown "subtitle")))
    (is (true? (get-in shown ["mode" "holds" "designer-save"])))
    (testing "a server older than this, whose draft is HTML: its own designer is to be shown"
      (is (= {"state" state "effects" [["elsewhere"]]}
             (designer/step state ["drafted" {"before" "x"} {"answer" {"source" "{}" "html" ""}}]))))
    (let [off   (assoc server :ask (fn [& _] {"failed" "no network"}))
          still (run off (run off state ["design-select" "0"]) ["design-set-prop" "title" {"value" "T"}])]
      (is (= ["View — no network" true] (map (designer/shown still) ["subtitle" "amiss"])))
      (is (= (get state "source") (get still "source")) "and nothing is lost"))))

(deftest the-menu-bar-holds-what-a-platform-has-no-item-of-its-own-for
  (testing "showing and hiding the properties is the View menu's, as an inspector's is"
    (is (= ["View" "View"] (map #(get-in designer/commands [% "menu"]) ["designer-hide-properties" "designer-show-properties"])))
    (is (= "cmd+opt+0" (get-in designer/commands ["designer-show-properties" "keys"])))
    (is (= "Show Properties" (get-in designer/commands ["designer-show-properties" "label"])) "the rest is the browser's"))
  (testing "Undo, Redo and Save are the platform's own items, so the table puts them in no menu"
    (is (every? #(nil? (get-in designer/commands [% "menu"])) ["designer-undo" "designer-redo" "designer-save"]))))

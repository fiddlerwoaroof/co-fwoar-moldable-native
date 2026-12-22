(ns co.fwoar.moldable-native.designer
  "The designer for a port that draws natively: what it reads to open, what each of its
  commands leaves, and what is drawn of it, as pure functions of data. What the
  designer does is co.fwoar.moldable.working-copy's, the browser's too; its panes are
  co.fwoar.moldable.designing's; this joins the two to a port's loop.

  The designer is a tool in a mode (co.fwoar.moldable-native.loop/run-in-mode): while it
  is shown its commands are in force, the state they set is its frame's (the node
  selected, whether the properties are shown), and it says which apply. A port holds
  nothing of it but what `shown` gives, and does what `step` leaves: ask the store and
  hand the answer to the command named, ask the person, close."
  (:require [clojure.string :as str]
            [co.fwoar.moldable.designing :as designing]
            [co.fwoar.moldable.working-copy :as copy]
            [co.fwoar.moldable-native.loop :as loop]))

(def ^:private elsewhere
  "The commands of the designer's bar a port's designer has another control for — the
  platform's own for a window's sidebar and for closing one — and those of what it
  does not do yet: the copy is not tried in it, and nothing is asked first — and what
  is designed and how it stands, which its window's title and subtitle say."
  ["designer-hide-outline" "designer-show-outline" "designer-close"
   "designer-try" "designer-design" "designer-full" "designer-about"])

(def ^:private in-menus
  "Where a port's menu bar holds the designer's commands, beside those it has its own items
  for (Undo and Redo are the Edit menu's, Save the File menu's): showing and hiding the
  properties is the View menu's, as an inspector's is in a Mac app (facts#5bdaf0e4)."
  {"designer-hide-properties" {"menu" "View" "keys" "cmd+opt+0"}
   "designer-show-properties" {"menu" "View" "keys" "cmd+opt+0"}})

(def commands
  "The designer's command table in a port."
  (merge-with merge (apply dissoc copy/commands elsewhere) in-menus))

(defn opening
  "What is designed at a designer's address (/ui/<name>?design=1&…;
  co.fwoar.moldable.routes/design-address), and what to read of the store to open it ->
  {\"name\" \"params\" \"reads\" {what path}}, or nil where the address is no UI's.
  \"saved\" is the UI as the store has it: none (404) where it is a new one; \"models\" the
  models one may ask (none, where the store will not say: then nothing is asked)."
  [address]
  (let [{:strs [path query]} (loop/parse-address address)]
    (when-let [[_ name] (re-matches #"/ui/(.+)" (str path))]
      {"name"   name
       "params" query
       "reads"  {"session" "/api/session" "components" "/api/ui" "saved" (str "/api/ui/" name)
                 "models" "/api/models"}})))

(defn opened
  "The designer's state as it opens, given what was read ({what answer}; \"saved\" nil for
  a UI there is none of) — [\"open\"] is then its first command (`step`)."
  [{:strs [name params]} {:strs [session components saved models]}]
  (copy/opened name
               {"params"   params
                "saved"    (when saved (or (get saved "source") ""))
                "vocab"    (get components "components")
                "can-save" (boolean (some #{"design"} (get session "ops")))
                "close"    nil
                "frame"    {"pane" "node" "selected" nil "left" true "right" true "status" "" "bad" false
                            ;; (the request to a model, design-ask's in the bar: what it offers)
                            "models" models "can-ask" (boolean (and (seq (get models "models")) (some #{"ask"} (get session "ops"))))
                            "asking" false}}))

(defn- for-the-port
  "An effect as the port does it, or nil for one that is not its: it draws the designer
  from `shown` after every command, so nothing asks it to draw."
  [[effect path body command :as all]]
  (case effect
    "post"                 [effect (str "/api/" path) (cond-> body (= "ui-draft" path) (assoc "form" "panes")) command]
    ("confirm" "navigate") all
    nil))

(defn step
  "Run one of the designer's commands on its state -> {\"state\" \"effects\"}, the effects
  those left for the port:

    [\"post\" path body command]  post `body` to the server's `path`, and `step` `command`
                             with the answer last: {\"answer\" …} or {\"failed\" why}
    [\"confirm\" {\"title\" \"question\" \"ok\"} command]  ask, and `step` it where it is so
    [\"navigate\" address]     the designer is left
    [\"elsewhere\"]            the server does not draw a copy for a port (it is older than
                             this): its own designer is to be shown"
  [state command]
  (let [{:strs [effects] left "state" :as ran} (copy/run state command)
        answer (when (#{"drafted" "saved"} (first command)) (get (peek (vec command)) "answer"))]
    (cond
      (contains? ran "unknown")
      {"state" state "effects" []}

      (and answer (= "drafted" (first command)) (not= "panes" (get answer "form")))
      {"state" state "effects" [["elsewhere"]]}

      :else
      {"state" (cond-> left (and answer (= "saved" (first command))) (update "saves" (fnil inc 0)))
       "effects" (into [] (keep for-the-port) effects)})))

(def offered
  "The panes of the properties' side a port shows (co.fwoar.moldable.designing/panes):
  all but Dig, which is not drawn natively yet."
  ["node" "sources" "state" "edn"])

(defn- named
  "What is designed, as a window is titled: the component's name, or the UI's."
  [state]
  (let [name (get state "name")]
    (or (copy/view-tag name) name)))

(defn- standing
  "What is said under the title: what kind of thing it is, and how the copy stands where
  there is more to say than that it has changes, which the port marks in its own way."
  [state]
  (let [status (get-in state ["frame" "status"])
        kind   (if (copy/view-tag (get state "name")) "View" "UI")]
    (if (or (str/blank? status) (#{"saved" "unsaved changes"} status)) kind (str kind " — " status))))

(defn shown
  "What a port draws of the designer, but the canvas (`canvas`):

    \"mode\"        its mode, as the loop takes one: the commands in force, the frame's
                  state, which of them apply
    \"title\" \"subtitle\"  its window's
    \"edited\"      whether it holds changes that are not saved
    \"saves\"       how many times it has been saved
    \"status\" \"amiss\"  how the copy stands, and whether that is an error
    \"outline\" \"palette\" \"properties\" \"problems\"  panes
                  (co.fwoar.moldable.designing); no \"properties\" where nothing is selected.
                  While something is dragged (`step` [\"drag\" what], what a row or a
                  palette's item says it holds, until [\"drag-end\"]) the outline's gadget
                  says where it can be let go (\"drops\"), each with the command of the
                  designer's table that letting go there runs: design-edit, the browser's
    \"pane\" \"tabs\"  the pane the properties' side shows (one of `offered`), and the
                  gadget that chooses another (design-pane)
    \"sources\" \"state\" \"edn\"  the panes of the document's sources, its state and
                  interaction, and its text (co.fwoar.moldable.designing)
    \"right\"       whether the properties are shown
    \"selected\"    the path of the node selected (its indexes), or nil
    \"ask\"         what the request to a model offers — design-ask's presentation in the
                  bar (co.fwoar.moldable.command-views: \"design-ask\"): {\"models\" [{\"id\"
                  \"label\"} ...] (those available) \"default\" id \"can\" whether the session
                  may ask \"asking\" whether a request is under way}
    \"proposal\"    a model's answer not yet accepted or discarded: {\"model\" \"count\" (of its
                  commands) \"problems\" (how many it leaves)}, or nil — accepted by
                  design-accept, discarded by design-discard"
  [state]
  (let [draft    (get state "draft")
        selected (copy/selected state)
        node     (when selected (designing/node-at (get draft "outline") selected))
        rel      (designing/relations draft (get state "vocab") selected (get state "given") {:source (get state "source")})
        pane     (get-in state ["frame" "pane"])
        pane     (if (some #{pane} offered) pane "node")]
    {"mode"       {"commands" commands "state" (get state "frame") "holds" (apply dissoc (copy/holds state) elsewhere)}
     "title"      (named state)
     "subtitle"   (standing state)
     "edited"     (copy/dirty? state)
     "saves"      (get state "saves" 0)
     "status"     (str (get-in state ["frame" "status"]))
     "amiss"      (true? (get-in state ["frame" "bad"]))
     "outline"    (designing/outline-pane (get draft "outline") selected
                                          (some->> (copy/drops state) (mapv #(update % "command" (fn [c] ["design-edit" c])))))
     "palette"    (designing/palette-pane (:components (designing/relations nil (get state "vocab") nil)) (when node selected))
     "properties" (when node
                    (designing/node-pane draft node (designing/spec-of (get state "vocab") (get node "tag"))))
     "problems"   (designing/problems-pane (:problems rel))
     "pane"       pane
     "tabs"       (designing/tabs-pane pane offered)
     "sources"    (designing/sources-pane (:sources rel) (get-in state ["frame" "shown"]))
     "state"      (designing/state-pane (:slots rel) (:keys rel) (map first (:types rel)))
     "edn"        (designing/edn-pane (:text rel))
     "right"      (copy/side-open? state "right")
     "selected"   (when node selected)
     "ask"        (let [{:strs [models asking] can "can-ask"} (get state "frame")]
                    {"models"  (vec (for [{:strs [id label available]} (get models "models")
                                          :when (not (false? available))]
                                      {"id" id "label" (or label id)}))
                     "default" (get models "default")
                     "can"     (true? can)
                     "asking"  (true? asking)})
     "proposal"   (when-let [{:strs [commands model problems]} (get state "proposal")]
                    {"model" (str (or model "")) "count" (count commands) "problems" (count problems)})}))

;; What draws nothing is still there to be selected: a canvas says which nodes those are,
;; and what is to be read in the place of each.

(defn- awaited
  "The slots a node of the outline reads that hold nothing — itself, or through a source
  one of its properties names — by name, in order. An input that says it is optional is
  not waited for."
  [{:strs [sources state]} spec {:strs [props]}]
  (let [bare    (fn [x] (str/replace (str x) #"^:" ""))
        types   (into {} (for [p (get spec "props")] [(bare (get p "name")) (bare (get p "type"))]))
        read-in (fn [text] (map second (re-seq #"\[:state :([^\s\]]+)\]" (str/replace (str text) #"\[:optional \[[^\]]*\]\]" ""))))
        reads   (fn [[prop text]]
                  (case (get types prop)
                    "slot"   [(bare text)]
                    "source" (let [{:strs [query inputs]} (first (filter #(= (bare text) (get % "name")) sources))]
                               (concat (read-in query) (read-in inputs)))
                    (read-in text)))]
    (vec (distinct (filter #(contains? #{nil ""} (get state %)) (mapcat reads (sort-by key props)))))))

(def ^:private said-of-any
  "What a pane says whatever it draws: a pane with no more than this has nothing in it."
  ["tag" "kind" "path" "of" "props" "presents" "object" "uid" "token" "problem"])

(defn- empty-markup?
  "Is there nothing to see in the HTML a node draws?"
  [html]
  (and (not (re-find #"<(?:img|svg|canvas|video|iframe|input|button|select|textarea|hr)\b" html))
       (str/blank? (str/replace html #"<[^>]*>|&nbsp;" ""))))

(defn- draws-nothing?
  "Does the pane of a node draw nothing, as far as its data says? (A port finds out the
  rest as it draws: what came to no size.)"
  [{:strs [kind html children problem hidden] :as pane} waits]
  (boolean
   (or (= "behaviour" kind) hidden
       (if html (empty-markup? html)
           (and (empty? (dissoc (apply dissoc pane said-of-any) "children"))
                (empty? children)
                (or (= "container" kind) problem (seq waits)))))))

(defn- in-its-place
  "A pane with what is read where it is, if it draws nothing: \"placeholder\" {\"label\" its
  component and why, \"vacant\" whether it is known to draw nothing}."
  [draft vocab {:strs [path kind problem hidden] :as pane}]
  (if-let [{:strs [tag] :as node} (designing/node-at (get draft "outline") path)]
    (let [waits (awaited draft (designing/spec-of vocab tag) node)
          why   (cond
                  (seq waits)                         (str "waits for " (str/join ", " waits))
                  problem                             (if (map? problem) (or (get problem "message") "nothing to show") (str problem))
                  (or hidden (= "behaviour" kind))    "works unseen"
                  (= "container" kind)                "empty"
                  :else                               "nothing to show")]
      (assoc pane "placeholder" {"label" (str tag ": " why) "vacant" (draws-nothing? pane waits)}))
    pane))

(defn- with-placeholders
  "A canvas's panes, each node of the layout with its `in-its-place`."
  [draft vocab x]
  (cond
    (map? x)    (let [x (into {} (for [[k v] x]
                                   [k (if (#{"props" "doc" "table"} k) v (with-placeholders draft vocab v))]))]
                  (if (and (contains? x "tag") (vector? (get x "path"))) (in-its-place draft vocab x) x))
    (vector? x) (mapv #(with-placeholders draft vocab %) x)
    :else       x))

(defn canvas
  "The working copy drawn, as a pane tree to show as a picture: its commands are not in
  force (its table is empty), nothing in it acts. Each node of the layout says what is
  read in its place where it draws nothing (`in-its-place`), so that it can be seen and
  selected."
  [state]
  (let [{:strs [title root problems] drawn "state" :as draft} (get state "draft")]
    (cond-> {"title" title "state" (or drawn {}) "table" {} "problems" (or problems []) "regions" []}
      root (assoc "root" (with-placeholders draft (get state "vocab") root)))))

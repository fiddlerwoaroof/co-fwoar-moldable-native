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
  does not do yet: the copy is not tried in it, and nothing is asked first."
  ["designer-hide-outline" "designer-show-outline" "designer-close"
   "designer-try" "designer-design" "designer-full"])

(def commands
  "The designer's command table in a port."
  (apply dissoc copy/commands elsewhere))

(defn opening
  "What is designed at a designer's address (/ui/<name>?design=1&…;
  co.fwoar.moldable.routes/design-address), and what to read of the store to open it ->
  {\"name\" \"params\" \"reads\" {what path}}, or nil where the address is no UI's.
  \"saved\" is the UI as the store has it: none (404) where it is a new one."
  [address]
  (let [{:strs [path query]} (loop/parse-address address)]
    (when-let [[_ name] (re-matches #"/ui/(.+)" (str path))]
      {"name"   name
       "params" query
       "reads"  {"session" "/api/session" "components" "/api/ui" "saved" (str "/api/ui/" name)}})))

(defn opened
  "The designer's state as it opens, given what was read ({what answer}; \"saved\" nil for
  a UI there is none of) — [\"open\"] is then its first command (`step`)."
  [{:strs [name params]} {:strs [session components saved]}]
  (copy/opened name
               {"params"   params
                "saved"    (when saved (or (get saved "source") ""))
                "vocab"    (get components "components")
                "can-save" (boolean (some #{"design"} (get session "ops")))
                "close"    nil
                "frame"    {"pane" "node" "selected" nil "left" true "right" true "status" "" "bad" false}}))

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
                  (co.fwoar.moldable.designing); no \"properties\" where nothing is selected
    \"right\"       whether the properties are shown
    \"selected\"    the path of the node selected (its indexes), or nil"
  [state]
  (let [draft    (get state "draft")
        selected (copy/selected state)
        node     (when selected (designing/node-at (get draft "outline") selected))]
    {"mode"       {"commands" commands "state" (get state "frame") "holds" (apply dissoc (copy/holds state) elsewhere)}
     "title"      (named state)
     "subtitle"   (standing state)
     "edited"     (copy/dirty? state)
     "saves"      (get state "saves" 0)
     "status"     (str (get-in state ["frame" "status"]))
     "amiss"      (true? (get-in state ["frame" "bad"]))
     "outline"    (designing/outline-pane (get draft "outline") selected)
     "palette"    (designing/palette-pane (:components (designing/relations nil (get state "vocab") nil)) (when node selected))
     "properties" (when node
                    (designing/node-pane draft node (designing/spec-of (get state "vocab") (get node "tag"))))
     "problems"   (designing/problems-pane (:problems (designing/relations (select-keys draft ["problems"]) nil nil)))
     "right"      (copy/side-open? state "right")
     "selected"   (when node selected)}))

(defn canvas
  "The working copy drawn, as a pane tree to show as a picture: its commands are not in
  force (its table is empty), nothing in it acts."
  [state]
  (let [{:strs [title root problems] drawn "state"} (get state "draft")]
    (cond-> {"title" title "state" (or drawn {}) "table" {} "problems" (or problems []) "regions" []}
      root (assoc "root" root))))

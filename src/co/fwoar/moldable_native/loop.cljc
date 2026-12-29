(ns co.fwoar.moldable-native.loop
  "The command loop a native port drives, as pure functions of data: what a
  gesture on a presentation runs, the menu it raises, and what running a command
  does to the state. The port draws and asks; this decides, with the framework's
  own interaction model (co.fwoar.moldable.interact), so a tap on a phone runs
  what a click in the browser runs.

  Everything is JSON-shaped, as a pane tree is: the command table is the one a
  pane tree carries (\"table\"), a presentation is a cell of a view's rows
  ({\"object\" \"type\" \"eid\" \"also\"}, or a plain value with \"value\" true), and
  the state is {slot value}.

  A presentation drawn inside a view that has a table of its own says so
  (\"views\": such views' names, the innermost first — a pane has no elements to
  read it off, so the pane tree puts it on the presentation). Handed here as the
  pane gave it, a gesture on it is resolved against those views' translators over
  the document's, over the frame's; their commands are in the one table under the
  view's name (\"<view>.<name>\"), run as any other. A port does nothing for it.

  `run` does what the browser's command loop does with a command whose
  arguments are all in hand: it binds them, applies the effects on the state
  (set, clear, assign, unassign, drill) and hands every other effect back to the
  host, in order, for it to do (navigate, inspect, show-ui, tab, describe …).
  A command lacking an argument is not run: the host is told what it wants, to
  ask for it (a value in a sheet, an object by pointing) and run it again."
  (:require [clojure.string :as str]
            [co.fwoar.moldable.interact :as interact]
            [co.fwoar.moldable.kept :as kept]
            [co.fwoar.moldable.outbox :as outbox]
            [co.fwoar.moldable.progress :as progress]
            [co.fwoar.moldable.routes :as routes]
            [co.fwoar.moldable.sync :as sync]
            [co.fwoar.moldable.toolbar :as toolbar]
            [co.fwoar.moldable.trace :as trace]))

(def presentation interact/presentation)

(defn- json-presentation [{:keys [type object value? eid also json]}]
  (cond-> (or json {"type" type "object" object})
    value?      (assoc "value" true)
    eid         (assoc "eid" eid)
    (seq also)  (assoc "also" also)))

(defn- env
  "The interaction model's environment: the command table, the translators' tested
  answers, the input context (\"command\" at the top level; the wanted type while an
  argument is accepted) and the port's words for its gestures (nil: the browser's)."
  ([table tested] (env table tested nil nil))
  ([table tested context labels]
   (cond-> {:table table :context (or context "command") :tested (or tested {})}
     (map? labels) (assoc :labels labels))))

(defn- hit [{:keys [t result]}]
  (cond-> {"command"     (get t "command")
           "translator"  (get t "id")
           "doc"         (interact/label t)}
    result (assoc "result" (json-presentation result))))

(defn gesture
  "What a gesture (\"select\", \"describe\", \"menu\") on a presentation runs: the
  best translator that applies -> {\"command\" \"translator\" \"doc\" [\"result\"]},
  or nil when none does (the presentation is not sensitive to it). `tested` is
  the server's answer for the translators that ask the graph ({id {object
  answer}}); without it they do not apply."
  ([table tested p g] (gesture table tested p g nil))
  ([table tested p g context]
   (some-> (first (interact/applicable (env table tested context nil) (presentation p) g)) hit)))

(defn drop-hit
  "What letting presentation `dragged` go on presentation `target` runs: the best
  :drop translator for the two -> {\"command\" \"translator\" \"doc\"}, or nil when
  the target is no place to drop it. The host runs the command with `dragged` as
  \"object\" and `target` as \"target\"."
  [table tested dragged target]
  (some-> (first (interact/drops (env table tested) (presentation dragged) (presentation target))) hit))

(defn drop-target?
  "Is presentation `p` a place something might be dropped (a :drop translator names
  one of its types)? Where a port offers a drop at all."
  [table p]
  (interact/drop-target? table (presentation p)))

(defn- menu-of [items]
  (vec (for [{:keys [label gesture-label] :as item} items]
         (cond-> (assoc (hit item) "label" label)
           gesture-label (assoc "gesture" gesture-label)))))

(defn menu
  "The menu a presentation raises (a right click; a long press): one entry per
  command some translator offers -> [{\"command\" \"translator\" \"doc\" \"label\"
  [\"gesture\"]}], best first. \"gesture\" names how the entry is also made, where
  that gesture runs it, in the port's words (`labels`: {gesture words}; nil, the
  browser's). While an argument is accepted (`context`: its type), the entries
  are what answers it."
  ([table tested p] (menu table tested p nil nil))
  ([table tested p context labels]
   (menu-of (interact/menu-items (env table tested context labels) (presentation p)))))

(defn pointer-doc
  "The line said while the pointer is on a presentation (or a finger holds it): its
  type and what each gesture would do, in the port's words (`labels`) -> nil when
  nothing applies. While an argument is accepted (`context`), what answers it."
  [table tested p context labels]
  (interact/pointer-doc (env table tested context labels) (presentation p) (and context (not= "command" context))))

(defn answers
  "What a port draws a presentation by, all at once: what a click and a describe would
  run (`gesture`), the menu it raises (`menu`), the line said while it is pointed at
  (`pointer-doc`) and whether something might be dropped on it (`drop-target?`) ->
  {\"select\" \"describe\" \"menu\" \"line\" \"drops\"}, what it has nothing for left
  out. A port asks this of every presentation in a tree before it shows the tree, so
  that none of it is asked while drawing: what applies is looked for once, and the
  rest read off it."
  [table tested p context labels]
  (let [p    (presentation p)
        env  (env table tested context labels)
        hits (interact/applicable env p nil)]
    (into {}
          (remove (fn [[_ answer]] (or (nil? answer) (false? answer) (= [] answer))))
          {"select"   (some-> (interact/made-by hits "select") hit)
           "describe" (some-> (interact/made-by hits "describe") hit)
           "menu"     (menu-of (interact/menu-items env p hits))
           "line"     (interact/pointer-doc env p (and context (not= "command" context)) hits)
           "drops"    (interact/drop-target? table p)})))

(defn- kind-of
  "What `answers` can depend on of a presentation, at the top level: its types, the
  views it is inside, and what was answered of its object — by a tested translator
  or of a command about an object -> a key, or nil where the answers name the object
  itself (a translator gives another for it), so that it is answered for alone."
  [tested {:keys [type value? also views] :as p}]
  (let [k     (interact/object-key p)
        found (into {} (for [[id said] tested
                             [at answers] (if (= "commands" id) said {id said})
                             :let  [answer (when (map? answers) (get answers k))]
                             :when (some? answer)]
                         [[id at] answer]))]
    (when-not (some map? (vals found))
      [type (boolean value?) also views found])))

(defn all-answers
  "`answers` of many presentations, in their order. A page has hundreds of a few
  kinds: what is the same for two of them (`kind-of`) is worked out once."
  [table tested ps context labels]
  (let [top? (or (nil? context) (= "command" context))
        kept (volatile! {})]
    (mapv (fn [p]
            (let [p    (presentation p)
                  kind (when top? (kind-of tested p))]
              (or (when kind (get @kept kind))
                  (let [out (answers table tested p context labels)]
                    (when kind (vswap! kept assoc kind out))
                    out))))
          ps)))

(defn enabled?
  "May the command called `name` be run now (co.fwoar.moldable.interact/enabled?):
  the session holds the operations it names (the table's \"ops\"), and its :when,
  if it has one, was answered yes (`tested`'s \"commands\")? Asked of a command
  as it is written (`command`: [name arg ...], `given` what its arguments' names
  stand for, `state` what the slots hold), one whose :when is about an object it
  is given is answered for that object."
  ([table tested name] (interact/enabled? (env table tested) name))
  ([table tested [name & supplied] given state]
   (interact/enabled? (assoc (env table tested) :state state) name supplied given)))

(defn disabled
  "The commands of the table that may not be run now, by name: what a port draws
  disabled or not at all — a gadget, a menu's entry, a toolbar's item. (Their
  translators already do not apply: `gesture` and `menu` leave them out.) With the
  `state`, a command about what a slot holds (an argument taken from the slot,
  its :when asking about it) is answered for that object."
  ([table tested] (interact/disabled (env table tested)))
  ([table tested state] (interact/disabled (assoc (env table tested) :state state))))

(defn bare-keys
  "The keys pressed with no modifier that run a command now, while nothing is being
  typed into -> {key command-name} (co.fwoar.moldable.interact/bare-keys: what the
  browser's loop runs for the same press): a character, or a key the framework names
  (\"Home\" \"End\" \"PageUp\" \"PageDown\"). A command that is not enabled has no key.
  A port's key monitor, which must say whether a press is its own before it could ask,
  reads it: what a key does is never written in the port. (A chord is the menu bar's
  and the toolbar's to bind.)"
  ([table tested] (interact/bare-keys (env table tested)))
  ([table tested state] (interact/bare-keys (assoc (env table tested) :state state))))

(defn choice-of
  "What a view that :edits a kind of value offers as a menu, from its pane tree
  (co.fwoar.moldable.ui/edit-panes) -> {\"options\" [{\"value\" \"text\"} ...]
  \"value\" the one held}: those of the first option pane in it. Nil where it has
  none, or one with no options — a field that completes, for more than a menu holds:
  what is chosen there is asked in a sheet. A toolbar's \"choices\" view is drawn of
  it (co.fwoar.moldable.command-views): a menu of the values its command's argument
  may take."
  [tree]
  (letfn [(walk [x]
            (cond (map? x)        (let [g (get x "gadget")]
                                    (if (and (map? g) (= "option-pane" (get g "class")) (seq (get g "options")))
                                      g
                                      (some walk (vals (dissoc x "table")))))
                  (sequential? x) (some walk x)
                  :else           nil))]
    (when-let [g (walk tree)]
      (cond-> {"options" (vec (for [o (get g "options")] {"value" (str (get o "value")) "text" (str (get o "text"))}))}
        (some? (get g "value")) (assoc "value" (str (get g "value")))))))

(defn choosing
  "The commands of `table` a toolbar presents as \"choices\" (`:views {:toolbar
  \"choices\"}`), each with what its one argument is ([name kind]: `[name :any
  kind]`) and the value it stands at — what the state's slot of the argument's name
  holds — -> [[command kind value] ...], by name: what a port asks the view that
  :edits each kind for (`choice-of`)."
  [table state]
  (vec (for [[n cmd] (sort-by (comp str key) (get table "commands"))
             :when (and (map? cmd) (= "choices" (get-in cmd ["views" "toolbar"])))
             :let [[arg _ kind] (first (get cmd "args"))]
             :when (and (= 1 (count (get cmd "args"))) (string? kind) (seq kind))]
         [(str n) kind (let [v (get state (str arg))]
                         (some-> (if (map? v) (or (get v "object") (get v "value")) v) str not-empty))])))

(defn withheld
  "Why each command may not be run now, by name: said where it is drawn disabled, as a
  menu's entry is, and when it is run all the same. Given the table alone, those this
  session was not given the operations for (interact/withheld); with the answers
  (`tested`) and the `state`, every disabled one — its :when's :enabled-by where that
  is what does not hold (interact/hints: facts#1c19c138)."
  ([table] (interact/withheld (env table nil)))
  ([table tested state] (interact/hints (assoc (env table tested) :state state))))

(defn accept-prompt
  "What to say while an argument is wanted: pointed at (an object of `type`)."
  [prompt type]
  (interact/accept-prompt prompt type))

(def ^:private state-effects #{"set" "clear" "assign" "unassign" "drill"})

(defn- plain [x] (if (map? x) (:object x) x))
(defn- stored
  "What a gadget's assign puts in a slot: an object's ref, a value with its
  mark; empty clears it (a field emptied holds nothing)."
  [x] (if (map? x) (when (seq (str (:object x))) (interact/object-key x)) (not-empty x)))

(defn- given
  "What a set puts in a slot: what it was given, the empty text included (only
  `clear` and `unassign` empty a slot)."
  [x] (if (map? x) (when (some? (:object x)) (interact/object-key x)) x))

(def ^:private bound-arg interact/bound-arg)

(defn- apply-effect
  "One state effect on the state (as the browser's command loop does it)."
  [state [effect a b] depth]
  (case effect
    "set"      (assoc state a (given b))
    "clear"    (assoc state a nil)
    "assign"   (assoc state (plain a) (stored b))
    "unassign" (assoc state (plain a) nil)
    "drill"    (if-let [v (interact/drill (get state a) depth (plain b))] (assoc state a v) state)))

(defn- host-arg [x]
  (cond
    (not (map? x)) x
    (:type x)      (json-presentation x)
    :else          {"value" (str (:object x))}))

(def list-document
  "The document that lists the UIs there are: what the address of no UI in
  particular shows (`show-ui` with no name — /ui), as in the browser
  (co.fwoar.moldable.client/list-document). One of the screens the framework
  comes with, and the application's to change like any other."
  "uis")

(defn- ui-named
  "The name a `show-ui` command gives, plain or as a bound argument (\"\" where
  it gives none)."
  [[_ given]]
  (str (if (map? given) (get given "value" (get given "object")) given)))

(defn document
  "The UI document a command shows, where it is the router's `show-ui`
  (`[\"show-ui\" name]`, the name plain or as a bound argument): the one it
  names, or the list of them where it names none; nil for any other command."
  [command]
  (when (= "show-ui" (first command))
    (let [said (ui-named command)]
      (if (= "" said) list-document said))))

(defn- host-effect
  "An effect the host does, its bound arguments tagged as data: an object or
  value presentation as `{\"object\" \"type\" ...}`, a plain value as
  `{\"value\" text}`, and an unbound literal in `:do` as itself. A `show-ui`
  that names no UI is given the document that lists them (`list-document`): a
  host shows it as it shows any. A `design` is given the designer's address as
  its last argument, in place of the type a new view is of (`[\"design\" view
  object address]`): a host shows what is there, and makes no address itself."
  [[effect & xs]]
  (let [bound (into [effect] (map host-arg) xs)]
    (cond
      (and (= "show-ui" effect) (= "" (ui-named bound)))
      ["show-ui" {"value" list-document}]

      (= "design" effect)
      (let [[view object presents] (map plain xs)]
        [effect (nth bound 1 nil) (nth bound 2 nil)
         {"value" (routes/design-address view object presents)}])

      :else bound)))

(def accepted-key
  "The key of `given` saying a command's sheet was answered: it is not asked again."
  "moldable/accepted")

(def confirmed-key
  "The key of `given` saying a command's question was answered yes."
  "moldable/confirmed")

(def ^:private shown-value interact/shown-value)

;; The history of presentations (co.fwoar.moldable.interact): what was last
;; pointed at, the newest first, JSON-shaped as a pane gives a presentation. The
;; loop is a function, so whoever calls it holds the history (the core:
;; co.fwoar.moldable-native.api) and hands it to `run` in `given`.

(def history-key
  "The key of `given` holding the history of presentations: what an object a
  command lacks is offered from."
  "moldable/history")

(defn pointed
  "`history` after `command` is run with `given`: every presentation the command
  holds — one it names in `given` (a translator's \"object\", a drop's \"target\",
  an argument answered by pointing), or one given as itself (an object named in a
  sheet) — was pointed at, and is now the newest: the first argument last, so it is
  the first. A value (`{\"value\" text}`) is typed, not pointed at."
  [history [_ & supplied] given]
  (reduce interact/remember
          (vec history)
          (reverse (for [v supplied
                         :let [p (cond (string? v) (get given v) (map? v) v)]
                         :when (and (map? p) (contains? p "object"))]
                     p))))

(defn palette
  "Every command of `table` offered by name, narrowed to what was typed ->
  [{\"command\" \"doc\" [\"key\"] \"args\"} ...], the first what accepting the
  text runs (interact/palette: the browser's palette lists the same). `apple?`:
  whether the key is read in Apple's signs. `tested`: the answers the port holds
  (as `run` takes them) — a command that may not be run now is not offered."
  ([table text apple?] (interact/palette table text apple?))
  ([table text apple? tested] (interact/palette (env table tested) text apple?)))

(defn palette-step
  "The row of a palette's list selected after a step through it: `n` rows,
  `selected` the index selected now (nil: none), `by` +1 or -1 -> an index, or nil
  where there are no rows (interact/palette-step: the browser's arrow keys move
  the same way)."
  [n selected by]
  (interact/palette-step n selected by))

(defn completions
  "Of what a field that completes offers (`options`: [{\"value\" \"text\"} ...]),
  those that fit what was typed, at most `limit` of them (nil: the framework's)
  -> {\"options\" [...] \"total\" how many fit} (interact/matching-options: what
  the store answers the browser's field with). A port's searchable picker lists
  them."
  [options text limit]
  (let [found (interact/matching-options options text)]
    {"options" (vec (take (or limit interact/completion-limit) found))
     "total"   (count found)}))

(defn toolbar
  "The commands of `table` that take a place in a toolbar -> [[command group label
  title symbol gated key other-key] ...] (co.fwoar.moldable.toolbar/rows: the browser's bar
  holds the same): those that name a group (\"toolbar\") and are not a view's
  own, by group — the frame's own (\"primary\") last — then by their order. Asked
  of the table in force (`inherit`: the shown document's over the frame's), a
  document's command that names a group is among them while it is shown, and not
  once the frame's table is in force alone. A port makes its platform's toolbar of
  them; whether each may be run now is `disabled`'s to say."
  [table]
  (toolbar/rows table))

(defn run
  "Run a command `[name arg ...]` from `table` on `state`, as the browser's command
  loop runs it. An argument is a name in `given` (a translator's \"object\" is the
  presentation it fired on), a literal, or missing — and one it lacks that says
  a slot ([name type {\"slot\" slot}]) is what that slot of `state` holds, given
  as itself (interact/slot-args). -> one of

    {\"state\" (the new state) \"changed\" (whether it changed)
     \"effects\" [the effects left for the host, bound]}     it ran
    {\"asking\" {\"command\" \"doc\" \"args\" [{\"arg\" \"type\" [\"value\"] [\"is\"]}]}}
        it lacks a value (type \"any\"), or always asks (:sheet): every argument is
        asked for in one sheet — the view that :accepts the command, else a field
        for each — holding what it already has (\"value\"); the host runs
        (`accepted`) what the sheet gave, once
    {\"wanting\" {\"arg\" \"type\" \"index\" \"doc\" \"naming\" [\"default\"]}}
        it lacks an object: it is pointed at — or named instead, in the sheet
        \"naming\" says to ask (as \"asking\": one field, the argument's); what
        that sheet gives is the object (`named`), given as one pointed at is.
        \"default\": the presentation last pointed at that fits (of the history
        `given` holds under `history-key`), to offer — given as one pointed at
        is, where the person takes it
    {\"confirming\" {\"question\" \"doc\" \"values\" [text ...]}}
        it says what to confirm (:confirm): asked of what it was given, before
        anything is done; yes runs it again with `confirmed-key` in `given`
    {\"disabled\" {\"command\" \"doc\"}}
        it does not apply now (`enabled?`: an operation the session lacks, a :when
        that does not hold): it is not run, whatever named it
    {\"unknown\" name}

  and nothing run but in the first. `given` may hold \"depth\": the pane of a
  drill-down the gesture was made in. `tested` is the server's answers (as
  `gesture` takes them): without them a command that says :when is not enabled."
  ([table command given state] (run table command given state nil))
  ([table [name & supplied] given state tested]
  (if-let [cmd (get-in table ["commands" name])]
   (if (interact/runs? cmd)
    ;; a menu of commands' choice: the command it stands for is run in its place
    ;; (interact/chosen), and an option that names none runs nothing
    (if-let [chosen (interact/chosen cmd supplied)]
      (run table chosen given state tested)
      {"state" state "changed" false "effects" []})
    (let [specs   (vec (get cmd "args"))
          ;; an argument it lacks that says a slot is what the slot holds
          supplied (interact/slot-args specs supplied state)
          doc     (or (get cmd "doc") name)
          history (get given history-key)
          ;; what its arguments already are: not proposed for another of them
          taken   (for [v supplied :let [p (when (string? v) (get given v))] :when (map? p)] p)
          proposed (interact/default-args table history specs (vec supplied))
        missing (first (keep-indexed (fn [i [arg type]] (when (nil? (nth supplied i nil)) {"arg" arg "type" type "index" i}))
                                     specs))]
      (cond
        ;; (asked of the command as it is given: a :when about an object it has)
        (not (enabled? table tested (into [name] supplied) given state))
        {"disabled" {"command" name "doc" doc}}

        (and (not (get given accepted-key)) (interact/needs-sheet? cmd supplied))
        {"asking" {"command" name "doc" doc
                   "args" (vec (for [[i [arg type :as spec]] (map-indexed vector specs)
                                     :let [kind (interact/arg-kind spec)
                                           v (or (shown-value given type (nth supplied i nil))
                                                 ;; an object it lacks: the last pointed at that fits
                                                 (get proposed arg))]]
                                 ;; "is": the kind of value it says it is — asked for
                                 ;; through the view that :edits that kind
                                 (cond-> {"arg" arg "type" type}
                                   (some? v) (assoc "value" v)
                                   kind      (assoc "is" kind))))}}

        missing
        {"wanting" (let [default (interact/default-object table history (get missing "type") taken)]
                     (cond-> (assoc missing "doc" doc
                                    "naming" (interact/naming doc (get missing "arg") (get missing "type")))
                       default (assoc "default" default)))}

        (and (get cmd "confirm") (not (get given confirmed-key)))
        {"confirming" {"question" (get cmd "confirm") "doc" doc
                       "values" (vec (for [[i [_ type]] (map-indexed vector specs)]
                                       (str (shown-value given type (nth supplied i nil)))))}}

        :else
        (let [args (into {} (map-indexed (fn [i [arg type]]
                                           [arg (bound-arg given type (nth supplied i))])
                                         specs))
              depth (get given "depth")
              [state' effects]
              (reduce (fn [[s out] e]
                        (let [e (interact/bind-effect e args)]
                          (if (state-effects (first e))
                            [(apply-effect s e depth) out]
                            [s (conj out (host-effect e))])))
                      [state []]
                      (get cmd "do"))]
          {"state" state' "changed" (not= state state') "effects" effects}))))
    {"unknown" name})))

(defn said-as
  "What `run` handed back (`out`), its effects of the application's own said as
  effects every port does: `says` is the application's (fn [effect state]) -> the
  effects to do in its place ([[name arg ...] ...]: none, one or more), or nil
  for an effect it leaves as it is; asked with the state the command left. So an
  effect the browser's application does in its own script (going to the address
  of a view of what is shown) is the core's to say for a port, which only does
  what the framework names — `navigate`, `show-ui` … — and never what the
  application's own effects mean. `out` with no effects, or no `says`, is as it
  was."
  [out says]
  (if (and says (contains? out "effects"))
    (let [state (get out "state")]
      (update out "effects"
              (fn [effects]
                (into [] (mapcat (fn [e] (if-some [instead (says e state)] (map vec instead) [e])))
                      effects))))
    out))

(defn accepted
  "What a command's sheet gave (`values`: {argument text}, what each of its fields
  holds) -> the command to run again, with `accepted-key` in what it is given. Of a
  menu of commands' choice it is the command chosen that asked (`run`), and is run."
  [table command values]
  (let [cmd (get-in table ["commands" (first command)])
        [name & supplied] (or (interact/chosen cmd (rest command)) command)]
    (interact/accepted-command (vec (get-in table ["commands" name "args"])) name supplied values)))

(defn accepted-clears
  "What of a view that accepted its command where it stands is cleared, by what became
  of the command (`outcome`: \"done\", \"shown\", or anything else: nothing) — the
  framework's decision, the browser's too (interact/accepted-clears)."
  [outcome clears held]
  (interact/accepted-clears outcome clears held))

(defn underneath
  "A newer drawing of what is shown has come that nobody asked for (the server's
  after the device's own; after a rebuild of the graph): `said` {\"shown\" \"whole\"
  \"same\" \"own\"} -> {\"do\" \"keep\"|\"draw\"|\"note\"}, and for a note what it says and
  the command its gadget names (interact/underneath, interact/changed-note:
  facts#8d71877c; `own`, the rebuild a write of the session's own began, is drawn:
  facts#fb0046ce) — the framework's decision, the browser's too."
  [said]
  (let [what (interact/underneath said)]
    (cond-> {"do" what} (= "note" what) (merge interact/changed-note))))

(defn follow-asked
  "What a port asks to keep a pane it shows current (a view whose source says :follow:
  work going on in the background, co.fwoar.moldable.progress) -> {\"path\" \"body\"
  \"key\"}: the source's body, carried on the session's one stream under `key` (two
  panes of one key are one source's) — see `follow-requests`; each event of that key
  handed to `follow-answered`. Nil where the pane follows nothing — a wiki page, a form,
  a view drawn by views of its objects — and nothing is asked."
  [pane]
  (when-let [{:strs [path body]} (progress/follow-request pane)]
    {"path" path "body" body "key" (str path " " (pr-str (into (sorted-map) body)))}))

(defn follow-requests
  "What a port asks to make the session's one stream carry what its panes follow
  (facts#e0a96377, ticket:acf33e88) -> {\"requests\" [{\"path\" \"body\" \"opens\"} …],
  \"held\", \"opening\"}: `said` is {\"followed\" key -> body (`follow-asked`'s), \"held\"
  the keys the server carries, \"stream\" its id or nil, \"opening\"}, as
  progress/stream-requests reads it. A request that \"opens\" is the stream itself, read
  as Server-Sent Events, each event given to `follow-event`; the others are POSTed, and
  an answer that is not 200 given to `follow-refused`."
  [said]
  (let [out (progress/stream-requests said)]
    (assoc out "requests" (vec (for [{:strs [route body]} (get out "requests")]
                                 {"path" (str "/api/" route) "body" body "opens" (= "follow" route)})))))

(defn follow-event
  "An event of the session's stream -> {\"do\" \"opened\" \"stream\"} (ask `follow-requests`
  again with its id), {\"do\" \"route\" \"key\"} (give it to the panes that follow that
  key, each through `follow-answered`) or {\"do\" \"keep\" \"why\"} (progress/stream-event)."
  [event]
  (progress/stream-event event))

(defn follow-refused
  "A request of `follow-requests` (its \"path\") answered `status` (0: it failed on the
  way) -> \"reopen\" (the stream is gone: drop it, ask `follow-requests` again),
  \"unfollow\" (let go of the panes of the keys it named) or \"again\" (in a while)
  (progress/stream-refused)."
  [path status]
  (progress/stream-refused (let [p (str path)] (if (str/starts-with? p "/api/") (subs p 5) p)) status))

(defn follow-answered
  "An event of a followed pane's stream (`payload`) -> {\"do\" \"draw\" \"pane\"} the pane
  made again from it, {\"do\" \"keep\"} where it is the same, or {\"do\" \"keep\"
  \"why\"} where nothing is drawn of it (a keep-alive, an error the server said, a
  pane not made from rows). What is followed is watched, not read, so it is drawn as
  it comes (interact/underneath's `follows`: facts#7ac442e1); what is read never is."
  [pane payload]
  (cond
    (not (and (map? payload) (contains? payload "rows")))
    {"do" "keep" "why" (or (get payload "error") (when (= "alive" (get payload "type")) "alive") "no rows")}

    :else
    (if-let [made (progress/followed-pane pane payload)]
      (let [said (underneath {"shown" true "whole" true "same" (= made pane) "follows" true})]
        (cond-> said (= "draw" (get said "do")) (assoc "pane" made)))
      {"do" "keep" "why" "not drawn from rows"})))

(defn wrote
  "A command of the session's own wrote while `key` was shown (a port's: its document's
  name and state) -> the writes the port holds after (interact/wrote)."
  [written key]
  (interact/wrote written key))

(defn rebuilt
  "A rebuild has ended with `key` shown -> {\"own\" whether it is the session's own
  doing, \"written\" what the port holds after} (interact/rebuilt)."
  [written key]
  (interact/rebuilt written key))

(defn named
  "What the sheet that names a wanted object gave (`naming`: what `run` said to
  ask; `values`: {argument text}, what its field holds) -> the object, as a
  presentation to `give` the command, or nil where the field was left empty: it
  is still to be pointed at."
  [naming values]
  (let [{:strs [arg type]} (first (get naming "args"))]
    (interact/named type (get values arg))))

(def prepare-sheet interact/prepare-sheet)

(defn give
  "Fill argument `index` (0-based) of `command` (`[name arg ...]`) with `value`,
  padding intermediate missing arguments with nil."
  [command index value]
  (let [parts  (vec command)
        need   (+ (long index) 2)
        padded (if (< (count parts) need)
                 (into parts (repeat (- need (count parts)) nil))
                 parts)]
    (assoc padded (inc (long index)) value)))

(defn inherit
  "A command table that inherits from another (CLIM's :inherit-from): what a view
  shown in a frame can do is its own table over the frame's. Its commands, types
  and roots are the child's where it has them, else the parent's; its translators
  are the child's, then those of the parent the child lacks — a document's own
  outrank what it inherits — renumbered after the child's (a translator's tested
  answers are asked by its id, of the tree that carries it). Either may be nil
  or empty (a view the port makes itself has no table of its own)."
  [parent child]
  (let [parent (if (map? parent) parent {})
        child  (if (map? child) child {})
        own    (vec (get child "translators"))
        same   (set (map #(dissoc % "id") own))
        start  (inc (reduce max -1 (keep #(let [i (get % "id")] (when (number? i) i)) own)))
        more   (->> (get parent "translators")
                    (remove #(same (dissoc % "id")))
                    (map-indexed (fn [i t] (assoc t "id" (+ start i)))))]
    (-> (merge parent child)
        (assoc "commands" (merge (get parent "commands") (get child "commands"))
               "types" (merge (get parent "types") (get child "types"))
               "translators" (into own more)))))

;; A mode (the browser's is co.fwoar.moldable.client/mode!): a tool that takes the place
;; of what is shown — the designer — has commands of its own, in force over the rest
;; while it is shown, a state its commands set, and conditions only it knows (something
;; to undo). Here it is data, held by the port for as long as the tool is shown:
;; {"commands" {name command} "state" {slot value} "holds" {name true}}.

(defn in-mode
  "A command table with a `mode`'s commands over it: the one in force while its tool is
  shown. With no mode, the table."
  [table mode]
  (if-let [commands (not-empty (get mode "commands"))]
    (update (if (map? table) table {}) "commands" merge commands)
    table))

(defn mode-tested
  "The tested answers with what the `mode`'s tool says of its own commands: one that
  says it is conditional (\"tested\") applies where it is among those that hold."
  [tested mode]
  (if-let [commands (get mode "commands")]
    (update (or tested {}) "commands"
            #(merge (apply dissoc % (keys commands)) (get mode "holds")))
    tested))

(defn run-in-mode
  "`run` while a tool is shown. `table` is the one in force (`in-mode`), `tested` its
  answers (`mode-tested`). A command of the mode's own runs on the mode's state, and
  the answer says so (\"mode\" true): its \"state\" is the mode's, its effects are the
  tool's to do, and it is the tool that is drawn again, never the UI shown. Any other
  runs as `run` runs it, on `state`."
  [table command given state tested mode]
  (if (contains? (get mode "commands") (first command))
    (assoc (run table command given (or (get mode "state") {}) tested) "mode" true)
    (run table command given state tested)))

(defn address
  "What an address shows, by the application's route table (the :routes of its
  frame's :router: rows [pattern command extra]) -> the command to run, [name arg
  ...], its arguments the route's params in the order the command takes them (as
  the browser's co.fwoar.moldable.route runs it); nil where no route fits. The
  path is decoded, without its fragment; a slash ending it is not read."
  [table route-rows path]
  (let [path (if (and (> (count path) 1) (str/ends-with? path "/")) (subs path 0 (dec (count path))) path)]
    (when-let [{:keys [command params]} (routes/match (routes/compile-routes route-rows) path)]
      (into [command] (map (fn [[arg]] (get params arg))) (get-in table ["commands" command "args"])))))

(defn executed
  "Where a command that has run is shown, by the route table (as the browser's
  co.fwoar.moldable.route/executed! has the address follow it): `command` as `run`
  takes it, `given` the same -> {\"path\" \"history\"} (\"history\" \"replace\" where the
  route says so), or nil where no route is for it or an argument is missing."
  [table route-rows [name & supplied] given]
  (when-let [specs (get-in table ["commands" name "args"])]
    (let [args (into {} (map-indexed (fn [i [arg type]]
                                       (let [v (nth supplied i nil)]
                                         [arg (when (some? v) (:object (bound-arg given type v)))]))
                                     specs))]
      (when (every? some? (vals args))
        (when-let [{:keys [path history]} (routes/path-for (routes/compile-routes route-rows) name args)]
          {"path" path "history" history})))))

(defn shows
  "What the command an address runs shows, where the framework knows it — the
  router's own commands: a UI (`show-ui`: the list of UIs where it names none)
  -> {\"part\" \"ui\" \"kind\" \"ui\" \"name\"}; nil for any other, which is the
  application's to say (`current`'s `shows`)."
  [[name & args]]
  (when (= "show-ui" name)
    {"part" "ui" "kind" "ui" "name" (str (first args))}))

(defn current
  "What is being shown at an address, as the frame's :router provides it live (its
  :current: the rows the browser's router publishes as the address changes,
  co.fwoar.moldable.routes/current-rows) -> [[key kind path] ...], the most
  particular first, each key once: a row for the route itself where the address
  is one the table fixes (\"/m/ingest\": \"route:ingest\"), one keyed by the
  page's ref, one keyed \"ui:<name>\" where a UI is shown, one keyed
  \"route:<part>\"; none where no route fits the address. What follows the router
  — a row of links, a catalog — marks its own entry by these keys: the first of
  them it has. `shows`: what the application says a command shows ((fn
  [command]) -> {\"ref\" \"part\" \"kind\" \"name\" \"path\"}, or nil where it is
  not its own to say — the framework's answer, `shows`, is then taken); may be nil."
  ([table route-rows path] (current table route-rows path nil))
  ([table route-rows path application]
   (let [path (if (and (> (count path) 1) (str/ends-with? path "/")) (subs path 0 (dec (count path))) path)]
     (if-let [command (address table route-rows path)]
       (routes/current-rows
        (assoc (or (when application (application command)) (shows command) {})
               "route" (routes/own (routes/compile-routes route-rows) path)))
       []))))

;; A view an inspector did not work out. An inspector's pane has the pane of the view
;; it shows and, of each other, what to ask for ("pending": co.fwoar.moldable.ui's
;; inspect-pane). Choosing a tab is then neither an address nor a drawing of the UI:
;; the port hands the view's entry here with the UI it stands in, and is told what to
;; do for it.

(defn view-wanted
  "What a pending view needs -> {:key (what its pane is kept under, or nil) :request
  {\"path\" \"body\"} — posted to the store, under the port's own authority — or
  :draw true: made by the core from the copy it holds}, or nil where `entry` is no
  pending view.

  `drawn` is the UI its inspector was drawn in: {\"name\", \"state\", \"basis\" (what
  the store said it drew the UI over: without one nothing is kept, for nothing would
  say when it is no longer true), \"offline\" (drawn from the copy: so is the view,
  the two being of one graph)}. `have` is the stamp of the library and schema held."
  [drawn entry have]
  (let [{:strs [name state basis offline]} drawn
        {:strs [object view type] :as pending} (get entry "pending")]
    (when pending
      (if offline
        {:draw true}
        {:key     (kept/view-key {:basis basis :name name :state state :object object :view view :type type})
         :request {"path" "/api/ui-view"
                   "body" (cond-> {"name" name "state" (or state {}) "object" object "view" view "form" "pane"}
                            type (assoc "type" type)
                            have (assoc "have" have))}}))))

(def parse-query interact/parse-query)

(def state-query interact/state-query)

(defn parse-address
  "Classify and parse an `href` for session navigation:
  - same-document fragment (`#id`) -> `{\"anchor\" decoded-id}`
  - external URL (`https://…`, `mailto:…`) -> `{\"external\" true}`
  - internal address -> `{\"path\" decoded-path \"shown\" normalized-href
    \"query\" {k v} [\"fragment\" decoded-fragment]}`."
  [href]
  (when (string? href)
    (cond
      (str/starts-with? href "#")
      {"anchor" (interact/decode-component (subs href 1))}

      (let [[_ scheme] (when-not (str/starts-with? href "/")
                         (re-matches #"(?i)([a-z][a-z0-9+.-]*):.*" href))]
        (and scheme (not= "app" (str/lower-case scheme))))
      {"external" true}

      :else
      (let [rest      (if (re-matches #"(?i)app:.*" href) (subs href 4) href)
            fi        (str/index-of rest "#")
            raw-frag  (when fi (subs rest (inc fi)))
            pre-frag  (if fi (subs rest 0 fi) rest)
            qi        (str/index-of pre-frag "?")
            raw-query (when qi (subs pre-frag (inc qi)))
            raw-path  (if qi (subs pre-frag 0 qi) pre-frag)
            norm-path (cond (empty? raw-path) "/"
                            (str/starts-with? raw-path "/") raw-path
                            :else (str "/" raw-path))
            dec-path  (interact/decode-component norm-path)
            shown     (str norm-path
                           (when (some? raw-query) (str "?" raw-query))
                           (when (some? raw-frag) (str "#" raw-frag)))]
        (cond-> {"path"  dec-path
                 "shown" shown
                 "query" (parse-query raw-query)}
          (some? raw-frag) (assoc "fragment" (interact/decode-component raw-frag)))))))

(defn history-step
  "Pure reducer over session navigation history `{\"address\" current \"back\" [...] \"forward\" [...]}`:
  - `{\"op\" \"visit\" \"to\" address [\"history\" \"replace\"]}` -> `{address, back, forward}`
  - `{\"op\" \"back\"}` -> `{\"target\" prev \"address\" prev \"back\" [...] \"forward\" [...]}` (or nil)
  - `{\"op\" \"forward\"}` -> `{\"target\" next \"address\" next \"back\" [...] \"forward\" [...]}` (or nil)"
  [state op]
  (let [current (get state "address")
        back    (vec (get state "back"))
        forward (vec (get state "forward"))]
    (case (get op "op")
      "visit"
      (let [to      (get op "to")
            replace (= "replace" (get op "history"))]
        (if (or (nil? to) (= to current))
          {"address" current "back" back "forward" forward}
          (if (or replace (nil? current))
            {"address" to "back" back "forward" forward}
            {"address" to "back" (conj back current) "forward" []})))

      "back"
      (when (seq back)
        (let [target (peek back)]
          {"target"  target
           "address" target
           "back"    (pop back)
           "forward" (cond-> forward (some? current) (conj current))}))

      "forward"
      (when (seq forward)
        (let [target (peek forward)]
          {"target"  target
           "address" target
           "back"    (cond-> back (some? current) (conj current))
           "forward" (pop forward)}))

      nil)))

;; ------------------------------------------------------- writes: the device's outbox
;;
;; A write a command makes is not sent by the port: it is handed to the device's outbox
;; (co.fwoar.moldable.outbox), which says what to send and when, whether or not the
;; server is there. The port keeps the outbox (plain data, one for a connection), makes
;; each write's id, carries the requests it is told to and hands the answers back. What
;; a write is, when it is sent again and what becomes of one not taken are decided here.

(defn- plain-arg
  "An effect's argument as the browser's loop reads one: a value's text, an object's
  ref, a literal (\"=\" its mark of a value) — and nothing as nothing."
  [x]
  (cond (and (map? x) (string? (get x "value")))   (get x "value")
        (and (map? x) (contains? x "object"))      (get x "object")
        (and (string? x) (str/starts-with? x "=")) (subs x 1)
        :else x))

(defn write-effect
  "An effect `run` handed back ([name argument ...]) -> what a port does with it where it
  is the outbox's, or nil for any other effect:

    {\"step\" {\"op\" \"write\" \"write\" request}}        an effect that writes
    {\"step\" {\"op\" \"redo\"|\"discard\" \"draft\" id}}  a draft sent again, or let go of
    {\"step\" {\"op\" \"redo\" \"draft\" id \"text\" t}}  a draft settled with what the server
                                                    holds, and sent saying `t`
    {\"lacks\" why}                                   a write that cannot be made as it
                                                    is (a reply with no text): said,
                                                    and nothing is queued

  A step is handed to `outbox-step` with an \"id\" the port makes for it — a random
  UUID, which names no device and no person."
  [effect]
  (let [[effect-name & args] effect
        args (mapv plain-arg args)]
    (case effect-name
      "outbox-redo"    {"step" {"op" "redo" "draft" (str (first args))}}
      "outbox-settle"  {"step" {"op" "redo" "draft" (str (first args)) "text" (str (second args))}}
      "outbox-discard" {"step" {"op" "discard" "draft" (str (first args))}}
      (when-let [request (outbox/request (into [effect-name] args))]
        (if-let [lacks (get request "lacks")]
          {"lacks" lacks}
          {"step" {"op" "write" "write" request}})))))

(defn- told
  "What is said to the person of a write the server did not take: what it was, what
  the server said, and that it is kept."
  [{:strs [write outcome said status]}]
  (str "Not made: " (get write "doc" "a change") " — "
       (cond (#{401 403} status)   "this device may no longer write here"
             (seq said)            said
             (= "conflict" outcome) "the server holds something else"
             :else                  "the server refused it")
       ". It is kept as a draft."))

(defn outbox-step
  "One step of the device's outbox (co.fwoar.moldable.outbox/step: `outbox` as the port
  holds it, nil for none yet; `step` as there) -> what the port does next:

    \"state\"    the outbox to hold from now on
    \"keep\"     where it is there, what to keep durably — before anything else is done
    \"send\"     where it is there, the request to carry: {\"id\" \"method\" \"path\"
               \"headers\" \"body\" \"under\"} — its headers as they are (its id, the
               pairing it names). Its answer is handed back as the step {\"op\"
               \"answer\" \"id\" \"under\" (the request's own, which says which
               sending is answered) \"status\" \"outcome\" (the Write-Outcome header)
               \"pairing\" (the Write-Pairing header) \"body\"}; no answer as {\"op\"
               \"answer\" \"id\" \"under\" \"error\" text}. What any other answer
               of the server says of the pairing (the same header, or none) is handed
               on as it is heard, with the pairing the device was on when it made that
               request (\"pairing\" of the outbox it held then, 0 where it had none):
               {\"op\" \"paired\" \"name\" header \"under\" n}
    \"ask\"      where it is there (in \"send\"'s place: the device cannot name the
               pairing it is on, and sends no write until it can), a read to carry
               for what its answer says of the pairing and nothing else: {\"method\"
               \"path\" \"under\"}. Its answer is handed back as the step {\"op\"
               \"asked\" \"under\" (the ask's own) \"status\" \"pairing\" (the
               Write-Pairing header, or none)}; no answer as {\"op\" \"asked\"
               \"under\" \"error\" text}. Its body is dropped: the copy is not
               brought along by it
    \"did\"      what the step came to (as there), with \"id\" and \"why\"
    \"holds\"    whether a write is queued: the copy is not brought along while one is
    \"settled\"  the ids of the writes applied and not known to be in the copy yet: given
               to a catching up as it begins (`catch-up`), which says at its end which
               of them the copy has
    \"refresh\"  the last queued write was answered: bring the copy along now
    \"again\"    a write stays queued unanswered, or the ask was not answered with a
               name: ask `{\"op\" \"send\"}` when the server may be there again (the
               port's own waiting: it backs off)
    \"tell\"     a line to say to the person now (a write the server did not take)
    \"note\"     where anything waits or is kept as a draft, the discreet note saying so
               and the command that shows it: {\"text\" \"command\" \"label\"}"
  [outbox step]
  (let [out   (outbox/step outbox step)
        after (get out "state")
        did   (get out "did")
        says  (outbox/says after)]
    (cond-> (assoc out "holds" (outbox/holds? after) "settled" (outbox/settled after))
      (get out "send")              (update "send" (fn [r] (assoc r "path" (str "/api/" (get r "route")))))
      (get out "ask")               (update "ask" (fn [r] (assoc r "path" (str "/api/" (get r "route")))))
      (and (#{"applied" "conflict" "refused"} did) (not (outbox/holds? after)))
      (assoc "refresh" true)
      (= "again" did)               (assoc "again" true)
      (get out "draft")             (assoc "tell" (told (get out "draft")))
      (and (= "refused" did) (nil? (get out "draft"))) (assoc "tell" (get out "why"))
      says                          (assoc "note" {"text" says "command" ["show-outbox"] "label" "Show"}))))

(defn pending-objects
  "The objects the outbox's queued writes are about -> a set of refs: what shows one is
  marked as showing something not yet the server's."
  [outbox]
  (into #{} (comp (keep #(get % "about")) (filter seq)) (get outbox "queue")))

(defn mark-pending
  "A pane tree with every pane that presents an object a queued write is about marked
  (\"unsent\" true): a port draws its discreet mark there. The tree as it is where
  nothing is queued."
  [tree outbox]
  (let [about (pending-objects outbox)
        mark  (fn mark [x]
                (cond
                  (map? x)    (let [x (reduce-kv (fn [m k v] (let [v' (mark v)] (if (identical? v v') m (assoc m k v')))) x x)]
                                (if (and (sequential? (get x "presents"))
                                         (some #(and (map? %) (not (get % "value")) (about (get % "object"))) (get x "presents")))
                                  (assoc x "unsent" true)
                                  x))
                  (vector? x) (let [v (mapv mark x)] (if (every? true? (map identical? v x)) x v))
                  :else       x))]
    (if (seq about) (mark tree) tree)))

;; ------------------------------------------------------- the copy brought along
;;
;; What the copy asks the server and what it does with each answer (co.fwoar.moldable.sync
;; reads the answers; this says what follows): when to ask for the whole, how long a walk
;; may go on, what a refusal ends. The port carries each request and hands back what came.

(def walk-rounds "The requests one walk may make before the copy asks for the whole instead." 32)

(defn- ask-whole
  [state why]
  ;; (spec/sync, CatchUp: the copy says it holds nothing)
  (trace/emit! {:act "Hello" :root nil :meta nil})
  {"state" (assoc state "phase" "whole")
   "why"   why
   "ask"   {"method" "GET" "path" "/api/sync" "query" {"whole" "1"}}})

(defn- kept-whole [mark]
  (let [{:keys [root meta]} (sync/read-mark mark)]
    (trace/emit! {:act "RecvWhole" :root root :meta meta :taken true :more false})
    {"do" "whole" "version" mark}))

(defn- refusal [status message]
  (when (#{401 403} status) (trace/emit! {:act "RecvRefused"}))
  {"do" "refused" "status" status "message" (or message "")})

(defn catch-up
  "The device's copy brought to the server's, a step at a time. `state` is what the last
  step answered as \"state\" (nil to begin); `said` what happened:

    {\"op\" \"begin\" \"version\" v \"holds\" bool \"settled\" ids}
                                               begin: the version the copy is kept
                                               at (nil: none is kept), and what the
                                               outbox said last of itself: whether it
                                               holds a write, and what is settled
                                               (`outbox-step`)
    {\"op\" \"answer\" \"status\" n \"kind\" k \"mark\" m [\"behind\" bool] [\"error\" text]}
                                               the server's answer to what was asked:
                                               its status, its graph-sync and graph-mark
                                               headers, whether it has a graph-behind
                                               header, its \"error\" where it gave one
    {\"op\" \"take\" \"body\" text \"version\" v}   the body of the answer the last step
                                               said to take (\"take\"), in a core that
                                               has the copy loaded, and the version
                                               that copy is kept at (nil: no copy)
    {\"op\" \"failed\" \"error\" text}              the request did not come back

  `take` is (fn [body version]) -> what the copy made of an answer's body
  ({\"ask\"} | {\"done\" {\"version\"}} | {\"same\" …} | {\"whole\" why}: the core's
  `syncTake`). -> {\"state\" …} and one of

    \"ask\"   the next request ({\"method\" \"path\" [\"query\"] [\"body\"]}): carry it and
            hand back {\"op\" \"answer\" …} — in a walk (\"walk\" true) with its
            \"body\" too, to the core that has the copy
    \"take\"  load the copy in a core and hand it {\"op\" \"take\" \"body\" …}
    \"do\"    it is over: \"held\" (a write is queued: the copy waits for the outbox),
            \"none\" (the server has no such route), \"same\" (the copy is current),
            \"whole\" (keep the answer's body as the copy, at \"version\"), \"adopt\"
            (keep what the core now holds — `syncSnapshot` — at \"version\"),
            \"refused\" (\"status\" \"message\") or \"failed\" (\"error\"). Of a copy
            brought along or found current (\"whole\" \"adopt\" \"same\"), given
            \"settled\" at the beginning: \"refreshed\", the step to hand the outbox
            once the copy is kept — which of the device's own writes the copy has now:
            those settled when it was asked for, or none where the server's graph was
            not built since its last write (graph-behind), and then \"again\": bring
            the copy along once more in a while"
  [state said take]
  (let [{:strs [op status kind mark]} said
        ;; (of the answers to one catching up, the last to say what is sent: the first, or
        ;; the whole)
        state (cond-> state
                (and (= "answer" op) (get state "settled") (#{"first" "whole"} (get state "phase")))
                (assoc "behind" (boolean (get said "behind"))))
        {:strs [phase version rounds settled behind]} state
        over (fn [out]
               (cond-> out
                 settled              (assoc "refreshed" {"op" "refreshed" "ids" (if behind [] settled)})
                 (and settled behind) (assoc "again" true)))
        took (fn [state out]
               (cond
                 (get out "ask")  (if (>= (or rounds 0) walk-rounds)
                                    (ask-whole state "the walk went on too long")
                                    {"state" (assoc state "phase" "walk" "rounds" (inc (or rounds 0)))
                                     "walk"  true
                                     "ask"   (get out "ask")})
                 (get out "done") (over {"do" "adopt" "version" (get-in out ["done" "version"])})
                 (get out "same") (over {"do" "same"})
                 :else            (ask-whole state (str (get out "whole")))))]
    (case op
      "begin"  (if (get said "holds")
                 {"do" "held"}
                 {"state" (cond-> {"phase" "first" "version" (get said "version") "rounds" 0}
                            (get said "settled") (assoc "settled" (vec (get said "settled"))))
                  "ask"   (assoc (sync/asking (get said "version")) "method" "GET")})
      ;; (spec/sync, CatchUp: the device gives up on what it asked)
      "failed" (do (trace/emit! {:act "Timeout"})
                   {"do" "failed" "error" (str (get said "error"))})
      ;; (the copy and the version it is at are read together, as it is loaded)
      "take"   (let [version (get said "version")
                     state   (assoc state "version" version)]
                 (if (nil? version)
                   (ask-whole state "no copy is kept")
                   (took state (take (get said "body") version))))
      "answer" (case phase
                 "first" (cond
                           (= 404 status)     {"do" "none"}
                           (not= 200 status)  (refusal status (get said "error"))
                           (= "whole" kind)   (over (kept-whole mark))
                           (= "same" kind)    (let [{:keys [root meta]} (sync/read-mark version)]
                                                (trace/emit! {:act "RecvSame" :root root :meta meta :taken false :more false})
                                                (over {"do" "same"}))
                           (#{"difference" "walk"} kind) {"state" (assoc state "phase" "taking") "take" true}
                           :else              {"do" "none"})
                 ;; (409: the server let the tree go meanwhile)
                 "walk"  (cond
                           (= 200 status) (took state (take (get said "body") version))
                           :else          (do (trace/emit! {:act (if (#{401 403} status) "RecvRefused" "RecvGone")})
                                              (ask-whole state (str "the server answered " status))))
                 "whole" (cond
                           (and (= 200 status) (= "whole" kind)) (over (kept-whole mark))
                           (and (number? status) (not (#{200 404} status))) (refusal status (get said "error"))
                           :else (refusal 0 "the server did not send the whole graph"))
                 {"do" "failed" "error" "an answer to nothing asked"})
      {"do" "failed" "error" (str "no such step: " op)})))

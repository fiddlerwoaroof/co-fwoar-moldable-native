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

  `run` does what the browser's command loop does with a command whose
  arguments are all in hand: it binds them, applies the effects on the state
  (set, clear, assign, unassign, drill) and hands every other effect back to the
  host, in order, for it to do (navigate, inspect, show-ui, tab, describe …).
  A command lacking an argument is not run: the host is told what it wants, to
  ask for it (a value in a sheet, an object by pointing) and run it again."
  (:require [clojure.string :as str]
            [co.fwoar.moldable.interact :as interact]
            [co.fwoar.moldable.routes :as routes]))

(defn presentation
  "A JSON-shaped presentation -> the interaction model's ({:type :object :value?
  :eid :also}), carrying the one it was made from (:json), which is what the host
  is given back."
  [p]
  (cond-> {:type (get p "type") :object (get p "object") :json p}
    (get p "value")       (assoc :value? true)
    (get p "eid")         (assoc :eid (get p "eid"))
    (seq (get p "also"))  (assoc :also (vec (get p "also")))))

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

(defn menu
  "The menu a presentation raises (a right click; a long press): one entry per
  command some translator offers -> [{\"command\" \"translator\" \"doc\" \"label\"
  [\"gesture\"]}], best first. \"gesture\" names how the entry is also made, where
  that gesture runs it, in the port's words (`labels`: {gesture words}; nil, the
  browser's). While an argument is accepted (`context`: its type), the entries
  are what answers it."
  ([table tested p] (menu table tested p nil nil))
  ([table tested p context labels]
   (vec (for [{:keys [label gesture-label] :as item} (interact/menu-items (env table tested context labels) (presentation p))]
          (cond-> (assoc (hit item) "label" label)
            gesture-label (assoc "gesture" gesture-label))))))

(defn pointer-doc
  "The line said while the pointer is on a presentation (or a finger holds it): its
  type and what each gesture would do, in the port's words (`labels`) -> nil when
  nothing applies. While an argument is accepted (`context`), what answers it."
  [table tested p context labels]
  (interact/pointer-doc (env table tested context labels) (presentation p) (and context (not= "command" context))))

(defn accept-prompt
  "What to say while an argument is wanted: pointed at (an object of `type`)."
  [prompt type]
  (interact/accept-prompt prompt type))

(def ^:private state-effects #{"set" "clear" "assign" "unassign" "drill"})

(defn- plain [x] (if (map? x) (:object x) x))
(defn- stored [x] (if (map? x) (interact/object-key x) (not-empty x)))

(defn- apply-effect
  "One state effect on the state (as the browser's command loop does it)."
  [state [effect a b] depth]
  (case effect
    "set"      (assoc state a (stored b))
    "clear"    (assoc state a nil)
    "assign"   (assoc state (plain a) (stored b))
    "unassign" (assoc state (plain a) nil)
    "drill"    (if-let [v (interact/drill (get state a) depth (plain b))] (assoc state a v) state)))

(defn- host-effect
  "An effect the host does, its arguments as data: a presentation as itself, a
  literal (an argument with no type) as the text it is."
  [effect]
  (mapv (fn [x] (cond (and (map? x) (:type x)) (json-presentation x)
                      (map? x)                 (:object x)
                      :else                    x))
        effect))

(def accepted-key
  "The key of `given` saying a command's sheet was answered: it is not asked again."
  "moldable/accepted")

(def confirmed-key
  "The key of `given` saying a command's question was answered yes."
  "moldable/confirmed")

(defn- shown-value
  "An argument as the command has it, as a sheet shows it: a name in `given`
  (a presentation) as its object, a literal as it is."
  [given v]
  (cond (and (string? v) (contains? given v)) (:object (presentation (get given v)))
        (string? v) v))

(defn run
  "Run a command `[name arg ...]` from `table` on `state`, as the browser's command
  loop runs it. An argument is a name in `given` (a translator's \"object\" is the
  presentation it fired on), a literal, or missing. -> one of

    {\"state\" (the new state) \"changed\" (whether it changed)
     \"effects\" [the effects left for the host, bound]}     it ran
    {\"asking\" {\"command\" \"doc\" \"args\" [{\"arg\" \"type\" [\"value\"]}]}}
        it lacks a value (type \"any\"), or always asks (:sheet): every argument is
        asked for in one sheet — the view that :accepts the command, else a field
        for each — holding what it already has (\"value\"); the host runs
        (`accepted`) what the sheet gave, once
    {\"wanting\" {\"arg\" \"type\" \"index\" \"doc\"}}
        it lacks an object: it is pointed at
    {\"confirming\" {\"question\" \"doc\" \"values\" [text ...]}}
        it says what to confirm (:confirm): asked of what it was given, before
        anything is done; yes runs it again with `confirmed-key` in `given`
    {\"unknown\" name}

  and nothing run but in the first. `given` may hold \"depth\": the pane of a
  drill-down the gesture was made in."
  [table [name & supplied] given state]
  (if-let [cmd (get-in table ["commands" name])]
    (let [specs   (vec (get cmd "args"))
          doc     (or (get cmd "doc") name)
          lacks-value? (some (fn [[i [_ type]]] (and (= "any" type) (nil? (nth supplied i nil))))
                             (map-indexed vector specs))
          missing (first (keep-indexed (fn [i [arg type]] (when (nil? (nth supplied i nil)) {"arg" arg "type" type "index" i}))
                                       specs))]
      (cond
        (and (seq specs) (not (get given accepted-key)) (or lacks-value? (get cmd "sheet")))
        {"asking" {"command" name "doc" doc
                   "args" (vec (for [[i [arg type]] (map-indexed vector specs)
                                     :let [v (shown-value given (nth supplied i nil))]]
                                 (cond-> {"arg" arg "type" type} (some? v) (assoc "value" v))))}}

        missing
        {"wanting" (assoc missing "doc" doc)}

        (and (get cmd "confirm") (not (get given confirmed-key)))
        {"confirming" {"question" (get cmd "confirm") "doc" doc
                       "values" (vec (for [i (range (count specs))]
                                       (str (shown-value given (nth supplied i nil)))))}}

        :else
        (let [args (into {} (map-indexed (fn [i [arg _]]
                                           (let [v (nth supplied i)]
                                             [arg (if (and (string? v) (contains? given v))
                                                    (presentation (get given v))
                                                    {:object v :eid nil})]))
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
          {"state" state' "changed" (not= state state') "effects" effects})))
    {"unknown" name}))

(defn accepted
  "What a command's sheet gave (`values`: {argument text}, what each of its fields
  holds) -> the command to run again, with `accepted-key` in what it is given, as
  the browser's command loop runs it: a value (type \"any\") is what was typed,
  marked as one; an object is the ref typed, and one left empty keeps what the
  command had, else is pointed at."
  [table [name & supplied] values]
  (let [specs (vec (get-in table ["commands" name "args"]))]
    (into [name]
          (map-indexed (fn [i [arg type]]
                         (let [had (nth supplied i nil)]
                           (if (contains? values arg)
                             (let [v (str (get values arg))]
                               (if (= "any" type)
                                 (str "=" v)
                                 (or (not-empty (str/trim v)) had)))
                             (or had (when (= "any" type) "=")))))
                       specs))))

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
    (let [args (into {} (map-indexed (fn [i [arg _]]
                                       (let [v (nth supplied i nil)]
                                         [arg (if (and (string? v) (contains? given v))
                                                (:object (presentation (get given v)))
                                                v)]))
                                     specs))]
      (when (every? some? (vals args))
        (when-let [{:keys [path history]} (routes/path-for (routes/compile-routes route-rows) name args)]
          {"path" path "history" history})))))

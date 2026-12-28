(ns co.fwoar.moldable-native.api
  "What the core a native port runs offers: the framework's portable code (co.fwoar.moldable.ui,
  views, graph) compiled for a JavaScript engine with no page — JavaScriptCore in
  the iOS and macOS apps, node in this library's tests. The port draws; this
  makes what it draws, with the same code the server uses, so a pane tree made
  on a device cannot differ from one the server would have made.

  A core is one script that leaves one object on the global, `moldableCore`:

    load(snapshot)          the graph: a snapshot as the server writes one
                            ({db: datascript's serializable form, schema, built,
                            stats}), as a JSON string or an object
    setLibrary(sources)     the composite components to draw with: {tag: EDN text}
    panes(source, state)    a UI document (its EDN text) in a state ({slot: value})
                            -> its pane tree (co.fwoar.moldable.ui/panes), as an object
    panesJSON(source, state) the same, as a JSON string (what a host bridging
                            strings wants)
    viewPane(data, state, ref, view, type)  one view of an object apart from its
                            UI, made from the view's data (what the server answers
                            POST /api/ui-view with) -> the view as an inspector's
                            pane lists it, as a JSON string, or null

  a view an inspector left pending (its pane has only the view shown: an entry with
  \"pending\" and no \"pane\"), asked for when its tab is chosen, every argument and
  answer a JSON string — `drawn` the UI it is in: {name state [basis] [offline]}:

    viewAsked(drawn, entry)            {view objects} where its pane is kept; {request:
                                       {path body}}, to be posted to the store; or {draw:
                                       true}, where the UI was drawn from the copy
    viewAnswered(drawn, entry, answer) the store's answer -> {view objects}, kept
    viewDrawn(drawn, entry)            {view objects}, made here over the graph loaded
                                       (`drawn` with the UI's \"source\")

  and the command loop (co.fwoar.moldable-native.loop), every argument and
  answer a JSON string:

    gesture(table, tested, presentation, gesture, context)  what the gesture runs, or null
    menu(table, tested, presentation, context, labels)       the menu it raises
    pointerDoc(table, tested, presentation, context, labels) the line said while it is pointed at
    answers(table, tested, state, context, labels, presentations, commands)
                                                             all of these for every
                                                             presentation of a tree, and
                                                             whether each command written
                                                             in its gadgets may be run
    acceptPrompt(prompt, type)                               what to say while an argument is wanted
    acceptPanes(command, supplied, specs, doc, source, ui)
                                                   the sheet a command's arguments are
                                                   asked for in; `source`, the document
                                                   it is run in, for that document's
                                                   own types
    run(table, command, given, state, tested)      what running a command does (one
                                                   that is not enabled is not run)
    disabled(table, tested, state)                 the commands that may not be run
                                                   now, by name: drawn disabled, or
                                                   not at all
    withheld(table)                                why a command may not be run, by
                                                   name, where the session was not
                                                   given the operations it needs
    enabledCommand(table, tested, command, given, state)
                                                   whether a command as written may
                                                   be run (true or false): one whose
                                                   :when is about an object it is
                                                   given, asked with that object
    applicable(source, objects, state)             the document's tested translators
                                                   answered for objects (refs) and,
                                                   given the state, its commands
                                                   that say :when — as the server's
                                                   /api/ui-applicable
    address(table, frame, path)                    the command an address runs, by
                                                   the route table of the frame
                                                   (a UI document's EDN text)

  a tool's mode, its commands in force while it is shown (loop/run-in-mode), and the
  designer, which is one (co.fwoar.moldable-native.designer), every argument and answer
  a JSON string:

    inMode(table, mode)                            the table in force
    modeTested(tested, mode)                       the answers in force
    runInMode(table, command, given, state, tested, mode)
                                                   `run`; {mode: true …} where the
                                                   command is the tool's
    designerOpening(address)                       what to read to open the designer
    designerOpened(opening, answers)               it is opened: what `designerStep` answers
    designerStep(command, frame)                   one of its commands run: {shown effects
                                                   [canvas]}, the canvas where it changed

  the copy brought up to date by difference (co.fwoar.moldable.sync), every answer a JSON
  string:

    syncAsk(version)                               what the copy asks the server first
    syncTake(answer, version)                      an answer taken over the graph loaded:
                                                   {done}, {same}, {ask} (a walk's next
                                                   request) or {whole}
    syncSnapshot()                                 the graph loaded, as a snapshot's text
    syncRoot()                                     the root of the tree of its facts
    syncStep(state, said)                          the catching up itself, a step at a
                                                   time: what to ask next, when to ask
                                                   for the whole, when it is over
                                                   (loop/catch-up) — a port carries the
                                                   requests and decides nothing

  writes, which go through the device's outbox whether or not the server is there
  (co.fwoar.moldable.outbox; loop/write-effect, loop/outbox-step), every argument and
  answer a JSON string. The port holds the outbox — plain data, one for a connection,
  kept durably — and this says what becomes of it:

    outboxEffect(effect)                           an effect `run` handed back -> the
                                                   outbox's step it is ({step} — the
                                                   port adds the id it makes for it),
                                                   {lacks} or null (not the outbox's)
    outboxStep(outbox, step)                       a step taken -> {state [keep] [send]
                                                   [ask] did holds settled [refresh] [again]
                                                   [tell] [note]}
    traced(f)                                      every step the sync and the outbox
                                                   take, said to f as JSON text (the
                                                   specification's actions: a run to
                                                   be checked against spec/sync)

  While the port's host object answers `outbox()` (the outbox it holds, as JSON text),
  what is drawn here is drawn over the copy with the device's own writes laid over it,
  the panes that present what a queued write is about are marked (\"unsent\"), and the
  document `outbox` lists what waits. The graph loaded is never changed by it: what
  the sync reads and `syncSnapshot` writes is the copy as the server sent it.

  What an object is, this does not say: an application's core is a namespace that
  tells the framework (co.fwoar.moldable.graph/adapt!), may `configure!` what its
  drawings are given, and calls `install!` — co.fwoar.moldable-native.core for the
  framework's own application, wiki.native for the wiki.

  The panes of a tree are kept from one drawing to the next (the framework's
  output records). One that draws what a capability answered is kept while the
  port's host object says the same `version()` — any string, changed whenever what
  the host answers from changes (a page's text kept since); a host with no such
  function is taken to answer the same for as long as the graph stands.

  Nothing reaches outside: no fetch, no page, no clock. What a component needs from
  elsewhere (a page's text) is a capability its host answers — through what the
  application `configure!`s, which may ask the port's host object (`host`); where
  nothing answers, a component that needs one draws as it does wherever the
  capability is missing."
  (:require [co.fwoar.moldable-native.designer :as designer]
            [co.fwoar.moldable-native.loop :as loop]
            [co.fwoar.moldable.cut :as cut]
            [co.fwoar.moldable.db :as d]
            [co.fwoar.moldable.files]
            [co.fwoar.moldable.graph :as graph]
            [co.fwoar.moldable.layout]
            [co.fwoar.moldable.outbox :as outbox]
            [co.fwoar.moldable.outbox-view]
            [co.fwoar.moldable.progress]
            [co.fwoar.moldable.kept :as kept]
            [co.fwoar.moldable.merkle :as merkle]
            [co.fwoar.moldable.routes :as routes]
            [co.fwoar.moldable.snapshot :as sent]
            [co.fwoar.moldable.sync :as sync]
            [co.fwoar.moldable.trace :as trace]
            [co.fwoar.moldable.ui :as ui]))

(defonce ^:private loaded (atom {:snapshot nil :library {}}))

(defonce ^:private application
  (atom {:given  (fn [_snapshot] {})
         :around (fn [draw] (draw))}))

(defn configure!
  "What the application's drawings are given beyond the library and the state:
  `:given`, (fn [snapshot]) -> a map merged into what co.fwoar.moldable.ui/panes
  and /accept-panes are given (its capabilities' answers: :text …); `:around`,
  (fn [draw]) -> (draw), with whatever bindings drawing needs."
  [m]
  (swap! application merge m))

(defn host
  "Ask the port's host object (globalThis.moldableHost, which the port sets) its
  `name`d function with `args` -> the answer, or nil where the host has no such
  function or answers null."
  [name & args]
  (let [h (unchecked-get js/globalThis "moldableHost")
        f (when (some? h) (unchecked-get h name))]
    (when (fn? f)
      (let [out (.apply f h (to-array args))]
        (when (some? out) out)))))

(defonce ^{:private true
           :doc "The outbox the host last answered with, read, and the copy with it laid over:
  [text outbox base shown]."}
  laid (atom nil))

(defn- held-outbox
  "The outbox the port holds (its host object's `outbox()`: JSON text), read — or nil
  where the host has none to say."
  []
  (let [text (host "outbox")]
    (when (and (string? text) (seq text))
      (if (= text (first @laid))
        (second @laid)
        (let [read (outbox/loaded (try (js->clj (js/JSON.parse text)) (catch :default _ nil)))]
          (reset! laid [text read nil nil])
          read)))))

(defn- shown
  "The graph as it is drawn: the copy loaded with the device's own writes — those the
  outbox holds — laid over it (co.fwoar.moldable.outbox/lay). The copy itself where
  nothing is laid; what is loaded is never changed."
  []
  (let [base (:snapshot @loaded)
        held (held-outbox)]
    (if (or (nil? base) (nil? held))
      base
      (let [[text read was over] @laid]
        (if (identical? was base)
          over
          (let [db   (outbox/lay (:db base) (:ident @graph/host) held)
                over (if (identical? db (:db base)) base (assoc base :db db))]
            (reset! laid [text read base over])
            over))))))

(defn- drawn-with
  "What a drawing is given: the application's (`configure!`'s :given, asked with the
  graph as it is drawn) and the outbox the port holds."
  [snapshot]
  (let [held (held-outbox)]
    (cond-> ((:given @application) snapshot) held (assoc :outbox held))))

(defn snapshot
  "The graph as it is drawn ({:db :built :stats :schema}: the copy loaded, the device's
  own writes laid over it), or nil: for what an application's core offers its port
  (`offer!`) that reads it."
  []
  (shown))

(defn- as-js [x] (if (string? x) (js/JSON.parse x) x))

(defn ^:export load
  "Take the graph to draw over (see the namespace's doc)."
  [snapshot]
  (swap! loaded assoc :snapshot (sent/load-snapshot snapshot) :tree nil :walking nil)
  nil)

(defn ^:export set-library
  "Take the composite components to draw with: {tag: EDN text}. One that does not
  read or check is left out, as the server's store leaves it out."
  [sources]
  (swap! loaded assoc :library (sent/load-library sources) :cache (ui/make-output-cache))
  nil)

(defonce ^:private framed (atom nil)) ; [text document]

(defn- framing
  "A document as the frame (its EDN text, or nil) shows it: with the tables of the
  panes it is put in (co.fwoar.moldable.ui/in-frame), as the server reads it."
  [source frame]
  (let [doc (ui/parse source)
        f   (when (and (string? frame) (seq frame))
              (if (= frame (first @framed))
                (second @framed)
                (let [d (try (ui/parse frame) (catch :default _ nil))]
                  (reset! framed [frame d])
                  d)))]
    (if f (ui/in-frame doc f) doc)))

(defn- tree [source state frame]
  (let [{:keys [library cache] :or {cache (ui/make-output-cache)}} @loaded
        {:keys [around]} @application
        snapshot (shown)
        held     (held-outbox)]
    (when-not (:cache @loaded)
      (swap! loaded assoc :cache cache))
    (cond->
     (around
      #(ui/panes snapshot (framing source frame)
                 (merge (drawn-with snapshot)
                        {:library     library
                         :cache       cache
                         ;; what the capabilities answer from is the host's: a pane
                         ;; that reads it is kept until the host says it holds
                         ;; something else (its `version`; a host that says none
                         ;; holds one thing for as long as the graph stands) — and
                         ;; the outbox it holds is one of the things it answers from
                         :cap-version (cond-> (or (host "version") :local) held (vector (first @laid)))
                         :state       (into {} (for [[k v] (js->clj (as-js (or state #js {})))] [(keyword k) v]))})))
      held (loop/mark-pending held))))

(defn ^:export panes
  "A UI document (its EDN text) in a state -> its pane tree, as an object; with the
  frame's EDN text, as the frame shows it."
  ([source state] (panes source state nil))
  ([source state frame] (clj->js (tree source state frame))))

(defn- slots [state] (into {} (for [[k v] state] [(keyword k) v])))

(defn- presented-as
  "The presentation type an object is asked for as: a plain value's."
  [ref type]
  (when (and (ui/value? ref) (seq type)) (keyword type)))

(defn- view-from
  "A view made from its data (an object, the store's answer) with the library and
  schema given -> as an inspector's pane lists it, or nil."
  [^js out {:keys [library schema]} state ref view type]
  (let [^js snap (.-snapshot out)
        {:keys [db given]} (cut/replay {:db      (d/from-serializable (.-db snap))
                                        :answers (.-answers out)
                                        :calls   (.-calls out)
                                        :given   (js->clj (.-given out))})
        {:keys [around]} @application]
    (:pane (around
            #(ui/view-drawing {:db db :schema schema :built (.-built snap)}
                              (ui/parse (.-source out))
                              (merge given {:library library :form :pane :state (slots state)})
                              ref view (presented-as ref type))))))

(defn- frame-of
  "The library and the schema that came with a view's data, or nil where it names them only."
  [^js out]
  (when-let [^js f (.-frame out)]
    {:library (sent/load-library (.-library f)) :schema (js->clj (.-schema f))}))

(defn ^:export view-pane
  "One view of an object apart from its UI, **made from the view's data** — what the
  server answers POST <api>/ui-view with (co.fwoar.moldable.store/view: the part of
  the graph its own drawing of the view read, its queries' answers and what its
  capabilities answered), as a JSON string or an object — in a state, for an object
  (`ref`; a plain value marked, and then `type` its presentation type) -> the view
  as an inspector's pane lists it ({tag title pane [design] [doc]}), a JSON string;
  null where the object has no such view. The library and the schema are the
  data's \"frame\" where it carries one, else those loaded here.

  It is the server's pane of that view: the same code over the same answers, and
  nothing is asked of the graph loaded here."
  [data state ref view type]
  (let [^js out (as-js data)]
    (when-let [pane (view-from out
                               (or (frame-of out) {:library (:library @loaded) :schema (:schema (:snapshot @loaded))})
                               (js->clj (as-js (or state #js {}))) ref view type)]
      (js/JSON.stringify (clj->js pane)))))

;; a view left pending, asked for when its tab is chosen (loop/view-wanted)

(defonce ^{:private true
           :doc "The views' panes made from the store's answers, kept under what they were made of (co.fwoar.moldable.kept)."}
  made-views
  (atom kept/none))

(defonce ^{:private true
           :doc "What the latest views' data was drawn with, the newest last: [[stamp {:library :schema}] ...]."}
  frames
  (atom []))

(defn- read-json [x] (js->clj (as-js x)))

(defn- view-said
  "A view made -> what the port is told: {\"view\" (as its inspector's pane lists it,
  inside the views its entry stands in) \"objects\" (what its gestures and gadgets may
  be asked about: `applicable`)}, a JSON string; null where there is none."
  [made entry]
  (when made
    (js/JSON.stringify (clj->js {"view" (ui/scoped-view made entry) "objects" (ui/drawn-objects (get made "pane"))}))))

(defn ^:export view-asked
  "A view its inspector left pending (`entry`, as the inspector's pane lists it) in the
  UI it is in (`drawn`: {name state [basis] [offline]}; loop/view-wanted) -> what is to
  be done for it: {view objects}, where it is kept; {request: {path body}}, to be
  posted to the store and its answer given to `view-answered`; or {draw: true}, to be
  made here (`view-drawn`). null where the entry leaves nothing pending."
  [drawn entry]
  (let [entry (read-json entry)
        {:keys [key request draw]} (loop/view-wanted (read-json drawn) entry (first (peek @frames)))]
    (if-let [made (when key (kept/recall @made-views key))]
      (view-said made entry)
      (cond request (js/JSON.stringify (clj->js {"request" request}))
            draw    (js/JSON.stringify #js {"draw" true})))))

(defn ^:export view-answered
  "What the store answered the request `view-asked` gave -> {view objects}, its pane
  made here of the data (or as the store made it, where what it read was not data),
  and kept while the store says the UI is drawn over the same thing."
  [drawn entry answer]
  (let [drawn (read-json drawn)
        entry (read-json entry)
        ^js out (as-js answer)
        {:strs [object view type]} (get entry "pending")
        stamp (.-stamp out)]
    (when-let [frame (frame-of out)]
      (swap! frames (fn [held] (vec (take-last 3 (conj (filterv #(not= stamp (first %)) held) [stamp frame]))))))
    (let [made (if-some [whole (.-view out)]
                 (js->clj whole)
                 (view-from out
                            (or (some (fn [[s f]] (when (= s stamp) f)) @frames)
                                (throw (js/Error. "the view's data names a library not held here")))
                            (get drawn "state") object view type))
          {:keys [key]} (loop/view-wanted drawn entry nil)]
      (when (and key made) (swap! made-views kept/remember key made))
      (view-said made entry))))

(defn ^:export view-drawn
  "A pending view made here, over the graph loaded — the copy — and what the
  application's capabilities answer from it -> {view objects}. `drawn` says the UI's
  \"source\" (its EDN text). Not kept: the copy says nothing of when it changes."
  [drawn entry]
  (let [{:strs [source state]} (read-json drawn)
        entry (read-json entry)
        {:strs [object view type]} (get entry "pending")
        {:keys [library]} @loaded
        {:keys [around]} @application
        snapshot (shown)]
    (view-said (:pane (around
                       #(ui/view-drawing snapshot (ui/parse source)
                                         (merge (drawn-with snapshot) {:library library :form :pane :state (slots state)})
                                         object view (presented-as object type))))
               entry)))

(def ^:private as-objects
  "The objects made of large parts of the pane trees given out lately, by the part
  (weakly: one is forgotten with its part). A tree is made again whenever anything
  in the document changes, and most of a new one is the same values as the last —
  a long page's own tree, which is kept — so what was made of them is made once."
  (js/WeakMap.))

(defn- key-of [k]
  ;; (the commonest first: asking what a value satisfies is the slow question)
  (cond (or (string? k) (number? k)) k
        (keyword? k) (name k)
        (symbol? k) (str k)
        (satisfies? IEncodeJS k) (-clj->js k)
        :else (pr-str k)))

(defn- object-of
  "`clj->js` of `x`, which is not changed afterwards: a part of it already made
  into an object is that object again. `made` counts the parts made on the way; a
  part of more than a few hundred is kept."
  [x made]
  (cond
    (or (nil? x) (string? x) (number? x) (boolean? x)) x
    (keyword? x) (name x)
    (symbol? x) (str x)
    (satisfies? IEncodeJS x) (-clj->js x)
    (or (map? x) (coll? x))
    (if-some [kept (.get as-objects x)]
      kept
      (let [before @made
            obj    (if (map? x)
                     (let [o (js-obj)]
                       (doseq [[k v] x] (unchecked-set o (key-of k) (object-of v made)))
                       o)
                     (let [a (array)]
                       (doseq [v x] (.push a (object-of v made)))
                       a))]
        (vswap! made inc)
        (when (> (- @made before) 300) (.set as-objects x obj))
        obj))
    :else x))

(defn ^:export panes-json
  "A UI document (its EDN text) in a state -> its pane tree, as a JSON string."
  ([source state] (panes-json source state nil))
  ([source state frame] (js/JSON.stringify (object-of (tree source state frame) (volatile! 0)))))

(defn- in [s] (js->clj (js/JSON.parse s)))
(defn- out [x] (js/JSON.stringify (clj->js x)))

(defonce ^{:private true
           :doc "The command tables read lately, and the tested answers with them, the newest
           last: [[text table] ...]."}
  tables-read
  (atom []))

(defn- in-table
  "A command table read from its JSON. Every call names one, the same one until
  another tree is shown: the last few read are kept."
  [s]
  (if-some [[_ table] (some (fn [[text :as kept]] (when (= text s) kept)) @tables-read)]
    table
    (let [table (in s)]
      (swap! tables-read #(conj (vec (take-last 3 %)) [s table]))
      table)))

(defn ^:export gesture
  "JSON strings in, JSON out: what a gesture on a presentation runs (or null), in an
  input context (null: the top level; a type while an argument is accepted)."
  [table tested p g context]
  (out (loop/gesture (in-table table) (in (or tested "{}")) (in p) g context)))

(defn ^:export drop-hit
  "JSON strings in, JSON out: what dropping one presentation on another runs (or
  null)."
  [table tested dragged target]
  (out (loop/drop-hit (in-table table) (in (or tested "{}")) (in dragged) (in target))))

(defn ^:export drop-target
  "JSON strings in, a boolean out: might something be dropped on this presentation?"
  [table p]
  (loop/drop-target? (in-table table) (in p)))

(defn ^:export menu
  "JSON strings in, JSON out: the menu a presentation raises, in an input context,
  its gestures in the port's words (JSON {gesture words}, or null)."
  [table tested p context labels]
  (out (loop/menu (in-table table) (in (or tested "{}")) (in p) context (some-> labels in))))

(defn ^:export pointer-doc
  "JSON strings in: the line said while a presentation is pointed at (or null)."
  [table tested p context labels]
  (loop/pointer-doc (in-table table) (in (or tested "{}")) (in p) context (some-> labels in)))

(defn ^:export answers
  "JSON strings in, JSON out: all a port draws by, for a tree's presentations and the
  commands its gadgets are written with, in an input context and the port's words as
  `menu` takes them -> {\"presentations\" [...] (loop/answers of each, in order)
  \"commands\" [...] (whether each may be run now, loop/enabled?)}. `state`: what the
  slots hold."
  [table tested state context labels presentations commands]
  (let [table  (in-table table)
        tested (in-table (or tested "{}")) ; the same for every batch of a page's
        state  (in (or state "{}"))
        labels (some-> labels in)]
    (out {"presentations" (loop/all-answers table tested (in presentations) context labels)
          "commands"      (mapv #(loop/enabled? table tested % {} state) (in commands))})))

(defn ^:export accept-prompt
  "What to say while an argument of `type` is wanted."
  [prompt type]
  (loop/accept-prompt prompt type))

(defonce ^{:private true
           :doc "What the application says its own effects are, in the framework's
  (effects!), or nil."}
  saying (atom nil))

(defn effects!
  "What an application's own effects are for a port, said in effects the
  framework names (loop/said-as): `f` is (fn [effect state]) -> the effects to do
  in its place, or nil for one it leaves to the port as it is — what the
  browser's application does in its own script (show the view of what is shown at
  its address), said once here, so that no port writes it again. Asked with the
  application's bindings (`configure!`'s `:around`)."
  [f]
  (reset! saying f)
  nil)

(defonce ^{:private true
           :doc "The history of presentations: what was last pointed at, the newest first
  (loop/pointed). The loop's state, kept here for as long as the core runs: every
  frame of the port shares it, and no port keeps one."}
  presented (atom []))

(defn ^:export run
  "JSON strings in, JSON out: what running a command does to the state. What the
  command was pointed at with (the presentations `given` holds for it) joins the
  history of presentations, and an object it lacks is offered from it
  (\"wanting\"'s \"default\"; a sheet's field proposed). `tested`: the answers
  the port holds (as `gesture` takes them); a command that is not enabled is not
  run ({\"disabled\" …}), and what it was pointed at with is not remembered. The
  effects it hands back are the framework's: one of the application's own is
  said as the application says it (`effects!`)."
  ([table command given state] (run table command given state nil))
  ([table command given state tested]
   (let [table   (in-table table)
         command (in command)
         given   (in (or given "{}"))
         tested  (in (or tested "{}"))
         ran     (loop/run table command (assoc given loop/history-key @presented) (in (or state "{}")) tested)
         says    @saying
         out'    (if says
                   ((:around @application) #(loop/said-as ran says))
                   ran)]
     (when-not (contains? out' "disabled")
       (swap! presented loop/pointed command given))
     (out out'))))

(defn ^:export disabled
  "JSON strings in, JSON out: the commands of the table that may not be run now,
  by name (loop/disabled). `state` (JSON, optional): what the slots hold — a
  command about what a slot holds is answered for that object."
  ([table tested] (disabled table tested nil))
  ([table tested state]
   (out (loop/disabled (in-table table) (in (or tested "{}")) (in (or state "{}"))))))

(defn ^:export bare-keys
  "JSON strings in, JSON out: the keys pressed with no modifier that run a command
  now, while nothing is typed into ({key command-name}: loop/bare-keys) — what a
  port's key monitor reads to know a press is a command's."
  ([table tested] (bare-keys table tested nil))
  ([table tested state]
   (out (loop/bare-keys (in-table table) (in (or tested "{}")) (in (or state "{}"))))))

(defn ^:export choices
  "The command table and the state (JSON strings) -> what each command the toolbar
  presents as \"choices\" offers, by name, as JSON ({name {options value}}): the menu
  of the view that :edits its argument's kind (loop/choosing, loop/choice-of), drawn
  over the graph loaded here with the value the argument stands at. A command left out
  is drawn as a button, and asks for its value in its sheet."
  ([table] (choices table nil))
  ([table state]
   (let [{:keys [library]} @loaded
         {:keys [around]} @application
         snapshot (shown)]
     (out (into {}
                (for [[command kind value] (loop/choosing (in-table table) (in (or state "{}")))
                      :let [offered (around #(loop/choice-of (ui/edit-panes snapshot library kind value (drawn-with snapshot))))]
                      :when offered]
                  [command offered]))))))

(defn ^:export withheld
  "The command table (JSON) -> why each command this session was not given the
  operations for may not be run, by name, as JSON (loop/withheld); given the answers
  and the state (JSON) too, why each disabled command is (what would enable it)."
  ([table] (out (loop/withheld (in-table table))))
  ([table tested state] (out (loop/withheld (in-table table) (in (or tested "{}")) (in (or state "{}"))))))

(defn ^:export enabled-command
  "JSON strings in -> whether a command as it is written (`command`: [name arg
  ...]; `given`: what its arguments' names stand for; `state`: what the slots
  hold) may be run now (loop/enabled?): a gadget's own command, asked with the
  object it gives."
  [table tested command given state]
  (loop/enabled? (in-table table) (in (or tested "{}")) (in command) (in (or given "{}")) (in (or state "{}"))))

(defn ^:export palette
  "The command table (JSON), what was typed and the answers the port holds
  (`tested`, JSON, as `run` takes them) -> the commands offered by name that it
  finds, as JSON ([{\"command\" \"doc\" [\"key\"] \"args\"} ...]): what a
  port's palette lists — none that may not be run now. `apple`: whether keys read
  in Apple's signs."
  ([table text apple] (palette table text apple nil))
  ([table text apple tested]
   (out (loop/palette (in-table table) (or text "") (boolean apple) (in (or tested "{}"))))))

(defn ^:export palette-step
  "How many rows a palette lists, the index selected (null: none) and a step (+1
  down, -1 up) -> the index selected after it, or null where there are no rows
  (loop/palette-step): what a port's arrow keys do."
  [n selected by]
  (let [i (loop/palette-step n (when (number? selected) selected) by)]
    (if (some? i) i js/undefined)))

(defn ^:export completions
  "What a completing field offers (JSON: [{\"value\" \"text\"} ...]), what was
  typed and how many to answer with (null: the framework's limit) -> JSON,
  {\"options\" [...] \"total\" n}: those that fit (loop/completions)."
  [options text limit]
  (out (loop/completions (in options) (or text "") (when (number? limit) limit))))

(defn ^:export presented-history
  "The history of presentations as it stands (JSON, the newest first): for a
  port's tests, and a port that shows it."
  []
  (out @presented))

(defn ^:export accepted
  "JSON strings in, JSON out: what a command's sheet gave ({argument text}) -> the
  command to run again (`run` it with \"moldable/accepted\" in what it is given)."
  [table command values]
  (out (loop/accepted (in-table table) (in command) (in values))))

(defn ^:export accepted-clears
  "JSON strings in, JSON out: what of a view that accepted its command where it
  stands is cleared — `outcome` (\"done\", \"shown\", else nothing), the live names
  of its acceptors and fields (its button's \"clears\"), what its files views held
  ({live [name ...]}) -> {\"release\" {live [name ...]} \"clear\" [live ...]}
  (loop/accepted-clears)."
  [outcome clears held]
  (out (loop/accepted-clears (str outcome) (in clears) (in held))))

(defn ^:export sync-ask
  "The copy's version (its mark, an ETag, or null) -> what it asks the server first, as a
  JSON string: {\"path\" \"query\"} (co.fwoar.moldable.sync/asking). Needs no graph."
  [version]
  (out (sync/asking (when (string? version) version))))

(defn- taken
  "`sync-take`, as data."
  [answer version]
  (let [{:keys [snapshot tree walking]} @loaded
        answer  (in answer)
        ;; (an answer that says its kind is the first of an attempt, never a round of a
        ;; walk: a walk kept from an attempt given up on is dropped, not gone on with —
        ;; a walk's first answer carries its root node as a round carries nodes)
        walking (when-not (and (map? answer) (contains? answer "sync")) walking)
        said (if (nil? snapshot)
               {:whole "no graph is loaded"}
               (sync/take-answer {:snapshot snapshot :mine tree :walking walking
                                  :version (when (string? version) version)}
                                 answer))]
    (cond
      (:ask said)
      (do (swap! loaded assoc :walking (:walking said) :tree (:mine (:walking said)))
          {"ask" (:ask said)})
      (:snapshot said)
      (do (swap! loaded assoc :snapshot (:snapshot said) :tree (:tree said) :walking nil)
          {"done" {"version" (:mark said)}})
      (:same said) (do (swap! loaded assoc :walking nil) {"same" {"version" (:mark said)}})
      :else (do (swap! loaded assoc :walking nil) {"whole" (:whole said)}))))

(defn ^:export sync-take
  "An answer of the server's to the copy (its JSON text: GET /api/sync's, or POST
  /api/sync-nodes's) taken over the graph loaded, whose version is `version` (a
  difference from another copy is not laid over it) -> a JSON string, one of
  {\"done\" {\"version\"}} — the graph loaded is now the server's, its version that
  mark; {\"same\" {\"version\"}}; {\"ask\" {\"method\" \"path\" \"body\"}}, the next
  request of a walk; {\"whole\" why}, the copy cannot follow and asks for the whole.
  What a walk has been sent is kept here between its steps, and the tree of the copy once
  it is made (co.fwoar.moldable.sync/take-answer). A walk is kept only for its own
  rounds: the first answer of another attempt (one that says its kind) begins anew,
  whether or not the port loaded the copy again."
  [answer version]
  (out (taken answer version)))

(defn ^:export sync-step
  "JSON strings in, JSON out: the copy's catching up, a step at a time (loop/catch-up:
  `state` what the last step answered, null to begin; `said` what happened) -> what the
  port does next. An answer's body is taken over the graph loaded here (`syncTake`), so
  the steps that carry one — \"take\", and a walk's answers — are asked of the core that
  has the copy loaded."
  [state said]
  (let [said (in said)]
    ;; (an attempt given up on leaves no walk behind)
    (when (= "failed" (get said "op")) (swap! loaded assoc :walking nil))
    (out (loop/catch-up (when (seq state) (in state)) said
                        (fn [body version] (taken body version))))))

(defn ^:export sync-root
  "The root of the tree of the facts of the graph loaded (co.fwoar.moldable.merkle), made
  here where it was not: what the copy holds, said in one hash. Null with no graph."
  []
  (when-let [s (:snapshot @loaded)]
    (let [t (or (:tree @loaded) (merkle/tree (:db s)))]
      (swap! loaded assoc :tree t)
      (:root t))))

(defn ^:export sync-snapshot
  "The graph loaded, as the server writes a snapshot (GET /graph.json's JSON text): what
  the copy keeps after it was brought up to date."
  []
  (let [s (:snapshot @loaded)
        o (clj->js {"built" (:built s) "schema" (:schema s) "stats" (:stats s)})
        db (d/serializable (:db s))]
    (unchecked-set o "db" (if (map? db) (clj->js db) db))
    (js/JSON.stringify o)))

(defn ^:export outbox-effect
  "A JSON string in, JSON out: an effect `run` handed back ([name argument ...]) -> the
  step of the outbox it is ({\"step\" …}: the port adds the \"id\" it makes for it and
  hands it to `outboxStep`), {\"lacks\" why} for a write that cannot be made as it is,
  or null for an effect that is not the outbox's (loop/write-effect)."
  [effect]
  (out (loop/write-effect (in effect))))

(defn ^:export outbox-step
  "JSON strings in, JSON out: the outbox the port holds (null: none yet) and a step ->
  what the port does next ({\"state\" [\"keep\"] [\"send\"] \"did\" \"holds\" …}:
  loop/outbox-step)."
  [held step]
  (out (loop/outbox-step (when (seq held) (in held)) (in step))))

(defn ^:export traced
  "Say every step the sync takes here (co.fwoar.moldable.trace: an action of spec/sync's
  CatchUp or SyncWrites — Hello, RecvDiff, Write, Send, RecvAck …) to `f`, a function
  of the event's JSON text; with no function, no more. Nothing the core does depends on
  it: it is for a run to be checked against the specification."
  [f]
  (trace/sink! ::port (when (fn? f) (fn [event] (f (js/JSON.stringify (clj->js event))))))
  nil)

(defn ^:export underneath
  "A JSON string in, JSON out: a newer drawing of what is shown has come that nobody
  asked for — {\"shown\" \"whole\" \"same\" \"own\"} -> {\"do\" \"keep\"|\"draw\"|\"note\"
  [\"text\" \"command\" \"label\"]} (loop/underneath)."
  [said]
  (out (loop/underneath (in said))))

(defn ^:export follow-asked
  "A JSON string in, JSON out: a pane shown -> what to ask to keep it current
  ({\"path\" \"body\" \"key\"}), or null where it follows nothing (loop/follow-asked)."
  [pane]
  (out (loop/follow-asked (in pane))))

(defn ^:export follow-requests
  "JSON string in, JSON out: what the session's stream carries and should -> the
  requests to make it so ({\"requests\" \"held\" \"opening\"}: loop/follow-requests)."
  [said]
  (out (loop/follow-requests (in said))))

(defn ^:export follow-event
  "JSON string in, JSON out: an event of the session's stream -> what to do with it
  (loop/follow-event)."
  [event]
  (out (loop/follow-event (in event))))

(defn ^:export follow-refused
  "A request against the stream (its path) and the status it was answered -> \"reopen\",
  \"unfollow\" or \"again\" (loop/follow-refused)."
  [path status]
  (loop/follow-refused path status))

(defn ^:export follow-answered
  "JSON strings in, JSON out: a followed pane and an event of its stream -> {\"do\"
  \"draw\" \"pane\"} or {\"do\" \"keep\" [\"why\"]} (loop/follow-answered)."
  [pane payload]
  (out (loop/follow-answered (in pane) (in payload))))

(defn ^:export wrote
  "JSON strings in, JSON out: a command of the session's own wrote while `key` was
  shown -> the writes the port holds after (loop/wrote)."
  [written key]
  (out (loop/wrote (in written) (in key))))

(defn ^:export rebuilt
  "JSON strings in, JSON out: a rebuild has ended with `key` shown -> {\"own\"
  \"written\"} (loop/rebuilt)."
  [written key]
  (out (loop/rebuilt (in written) (in key))))

(defn ^:export named
  "JSON strings in, JSON out: what the sheet naming a wanted object gave
  ({argument text}) -> the object to give the command, or null where it was left
  empty."
  [naming values]
  (out (loop/named (in naming) (in values))))

(defn ^:export prepare-sheet
  "JSON strings in, JSON out: sheet title, reads, initial live gadget state and what
  the port is to remember — given what it remembered ({name value}, or nothing)."
  ([asking view] (prepare-sheet asking view nil))
  ([asking view remembered]
   (out (loop/prepare-sheet (in asking) (when (some? view) (in view))
                            (when (some? remembered) (in remembered))))))

(defn ^:export give
  "JSON strings in, JSON out: splice `value` into `command` at 0-based `index`."
  [command index value]
  (out (loop/give (in command) index (in value))))

(defn- types-of
  "The types a UI document (its EDN text) declares for itself ({:ui/types …}), or
  nil where it declares none or does not read: what a sheet asked in that document
  finds an argument's accepting view through, as the server's store reads them from
  the document a request names (`&ui=`)."
  [source]
  (when (seq source)
    (let [types (try (:ui/types (ui/parse source)) (catch :default _ nil))]
      (when (map? types) {:ui/types types}))))

(defn ^:export accept-panes
  "The view that :accepts a command, drawn over the graph loaded here as a pane
  tree for a sheet -> JSON ({...the tree \"title\" \"args\"}), or null where no view
  accepts it. `supplied` is {argument value} (JSON). Given the command's signature
  (`specs`: JSON, [[argument type] ...]) and what it is called (`doc`), a command
  no view accepts has the sheet its signature makes, and the answer is not null.
  Given the document the command is run in (`source`: its EDN text), an argument
  whose type only that document declares (`:ui/types`) is asked for by the view
  that accepts one of its supertypes there. `ui`: that document's name — a view
  that accepts that document's own command is found by it."
  ([command supplied] (accept-panes command supplied nil nil nil nil))
  ([command supplied specs doc] (accept-panes command supplied specs doc nil nil))
  ([command supplied specs doc source] (accept-panes command supplied specs doc source nil))
  ([command supplied specs doc source ui]
   (let [{:keys [library]} @loaded
         {:keys [around]} @application
         snapshot (shown)
         specs (when (seq specs) (in specs))
         types (types-of source)]
     (out (around #(ui/accept-panes snapshot library command (in (or supplied "{}"))
                                    (cond-> (drawn-with snapshot)
                                      (seq specs) (assoc :specs (mapv vec specs) :doc (not-empty doc))
                                      types       (assoc :types types)
                                      (seq ui)    (assoc :ui ui))))))))

(defn ^:export edit-panes
  "The view that :edits a kind of value, drawn over the graph loaded here as a
  pane tree -> JSON ({...the tree \"title\" \"value\"}: the live name the edited
  value is read under), or null where no view a port can draw edits that kind.
  `value` is the value as it stands, as written (or nothing)."
  ([kind] (edit-panes kind nil))
  ([kind value]
   (let [{:keys [library]} @loaded
         {:keys [around]} @application
         snapshot (shown)]
     (out (around #(ui/edit-panes snapshot library kind (not-empty value) (drawn-with snapshot)))))))

(defn ^:export applicable
  "A UI document (its EDN text) and the objects shown (refs, JSON) -> which of its
  tested translators apply to which ({id {ref answer}}), as JSON: what the server
  answers, asked of the graph loaded here. Given the state the UI is in (JSON),
  also which of its commands that say :when apply (\"commands\")."
  ([source objects] (applicable source objects nil))
  ([source objects state] (applicable source objects state nil))
  ([source objects state frame]
   (out (ui/applicable (shown) (framing source frame) (vec (in objects)) (:library @loaded)
                       (when (seq state) (in state))))))

(defn ^:export inherit
  "JSON strings in, JSON out: a command table that inherits from another — the
  child's (a view's) over the parent's (its frame's); see loop/inherit."
  [parent child]
  (out (loop/inherit (in parent) (in child))))

(defn ^:export address
  "The command table (JSON), the application's frame (a UI document's EDN text: the
  one whose :router holds the route table) and a decoded path -> the command that
  address runs, as JSON, or null where no route fits."
  [table frame path]
  (out (loop/address (in-table table) (routes/of-document (ui/parse frame)) path)))

(defn ^:export document
  "A command (JSON: what an address runs, `address`) -> the name of the UI document
  it shows where it is the router's `show-ui` — the list of the UIs where it names
  none (loop/list-document) — as JSON, or null for any other command."
  [command]
  (out (loop/document (in command))))

(defonce ^{:private true
           :doc "What the application says a command shows (shows!), or nil."}
  showing (atom nil))

(defn shows!
  "What an application's own commands show, for the router's live data
  (loop/current): `f` is (fn [command]) -> {\"ref\" \"part\" \"kind\" \"name\"
  \"path\"} — the page shown and the part of the application it belongs to — or
  nil for a command that is not its own to say (the framework's answer is then
  taken)."
  [f]
  (reset! showing f)
  nil)

(defn ^:export current
  "The command table (JSON), the application's frame (its EDN text) and a decoded
  path -> what is being shown there, the rows of the router's live :current as
  JSON ([[key kind path] ...]: loop/current)."
  [table frame path]
  (let [around (:around @application)]
    (out (around #(loop/current (in-table table) (routes/of-document (ui/parse frame)) path @showing)))))

(defn ^:export toolbar
  "The command table (JSON) -> the commands that take a place in a toolbar, as
  JSON ([[command group label title symbol gated key other-key] ...]: loop/toolbar) — the rows
  of a :commands component's live :toolbar, for the table in force."
  [table]
  (out (loop/toolbar (in-table table))))

(defn ^:export executed
  "The command table (JSON), the application's frame (its EDN text), a command that
  has run and what it was given (JSON, as `run` takes them) -> where it is shown,
  {\"path\" \"history\"} as JSON, or null where no route is for it."
  [table frame command given]
  (out (loop/executed (in-table table) (routes/of-document (ui/parse frame)) (in command) (in given))))

(defn ^:export parse-address
  "Classify and parse an href for session navigation -> JSON, or null."
  [href]
  (out (loop/parse-address href)))

(defn ^:export state-query
  "Encode non-nil state slots (JSON) as a canonical query string."
  [state]
  (loop/state-query (in (or state "{}"))))

(defn ^:export history-step
  "Pure reducer step over navigation history (JSON strings in, JSON out)."
  [state op]
  (out (loop/history-step (in (or state "{}")) (in op))))

(defn ^:export grid-value
  "A grid gadget's columns and its rows — each row's cells as the text in their
  boxes — (JSON) -> the rows as written (EDN text): what the gadget holds under
  its live name once a cell is changed, a row added or one taken out
  (co.fwoar.moldable.ui/grid-value)."
  [columns rows]
  (ui/grid-value (vec (in columns)) (vec (in rows))))

(defn ^:export in-mode
  "JSON strings in, JSON out: a command table with a mode's commands over it."
  [table mode]
  (out (loop/in-mode (in-table table) (in mode))))

(defn ^:export mode-tested
  "JSON strings in, JSON out: the tested answers with what a mode says of its commands."
  [tested mode]
  (out (loop/mode-tested (in (or tested "{}")) (in mode))))

(defn ^:export run-in-mode
  "JSON strings in, JSON out: `run` while a tool is shown — a command of its own is run
  on the mode's state, and the answer says so (loop/run-in-mode)."
  [table command given state tested mode]
  (let [mode (in mode)]
    (out (loop/run-in-mode (in-table table) (in command) (in (or given "{}")) (in (or state "{}"))
                           (loop/mode-tested (in (or tested "{}")) mode) mode))))

(defonce ^{:private true
           :doc "The designer's state: one designer to a core, kept here as long as it is open."}
  designing (atom nil))

(defn- design!
  "Run a command of the designer's on `state` -> what the port is told: what is shown of it,
  what is left to do and, where the copy was drawn again, its canvas."
  [state command]
  (let [{:strs [effects] left "state"} (designer/step state command)]
    (reset! designing left)
    (js/JSON.stringify
     (object-of (cond-> {"shown" (designer/shown left) "effects" effects}
                  (not (identical? (get state "draft") (get left "draft"))) (assoc "canvas" (designer/canvas left)))
                (volatile! 0)))))

(defn ^:export designer-opening
  "A designer's address -> {\"name\" \"params\" \"reads\"}, JSON, or null (designer/opening)."
  [address]
  (out (designer/opening address)))

(defn ^:export designer-opened
  "JSON strings in: the designer begun on what was read for an `opening` ({what
  answer}) -> as `designer-step` answers."
  [opening answers]
  (design! (designer/opened (in opening) (in answers)) ["open"]))

(defn ^:export designer-step
  "JSON strings in, JSON out: a command of the designer's run, with its frame's state as
  the loop holds it (the mode's) -> {\"shown\" \"effects\" [\"canvas\"]}."
  [command frame]
  (let [state @designing]
    (when (nil? state) (throw (js/Error. "no designer is open")))
    (design! (cond-> state (some? frame) (assoc "frame" (in frame))) (in command))))

(defonce ^:private offers (atom {}))

(defn offer!
  "What an application's core offers its port beyond the framework's own (the wiki's:
  a formula's MathML): `f`, strings in and a string (or nil) out, called by the port
  as `moldableCore.offered(name, ...args)`."
  [name f]
  (swap! offers assoc name f))

(defn ^:export offered
  "The application's offer `name` (offer!) given the rest of the arguments -> its
  answer, or null where nothing is offered by that name."
  [name & args]
  (if-let [f (get @offers name)]
    (apply f args)
    nil))

(defn install!
  "Leave the core's object on the global, `moldableCore` (see the namespace's doc)."
  []
  (set! (.-moldableCore js/globalThis)
        #js {:load       load
             :setLibrary set-library
             :panes      panes
             :panesJSON  panes-json
             :viewPane   view-pane
             :viewAsked    view-asked
             :viewAnswered view-answered
             :viewDrawn    view-drawn
             :gesture    gesture
             :dropHit    drop-hit
             :dropTarget drop-target
             :menu       menu
             :pointerDoc pointer-doc
             :answers    answers
             :acceptPrompt accept-prompt
             :run          run
             :palette      palette
             :paletteStep  palette-step
             :completions  completions
             :presented    presented-history
             :disabled     disabled
             :withheld     withheld
             :bareKeys     bare-keys
             :enabledCommand enabled-command
             :accepted     accepted
             :acceptedClears accepted-clears
             :underneath   underneath
             :followAsked    follow-asked
             :followAnswered follow-answered
             :followRequests follow-requests
             :followEvent    follow-event
             :followRefused  follow-refused
             :wrote        wrote
             :rebuilt      rebuilt
             :syncAsk      sync-ask
             :syncTake     sync-take
             :syncSnapshot sync-snapshot
             :syncRoot     sync-root
             :syncStep     sync-step
             :outboxEffect outbox-effect
             :outboxStep   outbox-step
             :traced       traced
             :named        named
             :prepareSheet prepare-sheet
             :give         give
             :acceptPanes  accept-panes
             :editPanes    edit-panes
             :choices      choices
             :applicable   applicable
             :inherit      inherit
             :address      address
             :document     document
             :executed     executed
             :current      current
             :toolbar      toolbar
             :parseAddress parse-address
             :stateQuery   state-query
             :historyStep  history-step
             :gridValue    grid-value
             :inMode       in-mode
             :modeTested   mode-tested
             :runInMode    run-in-mode
             :designerOpening designer-opening
             :designerOpened  designer-opened
             :designerStep    designer-step
             :offered      offered}))

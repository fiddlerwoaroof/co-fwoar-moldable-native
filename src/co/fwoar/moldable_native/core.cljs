(ns co.fwoar.moldable-native.core
  "The core a native port runs: the framework's portable code (co.fwoar.moldable.ui,
  views, graph) compiled for a JavaScript engine with no page — JavaScriptCore in
  the iOS and macOS apps, node in this library's tests. The port draws; this
  makes what it draws, with the same code the server uses, so a pane tree made
  on a device cannot differ from one the server would have made.

  It is one script that leaves one object on the global, `moldableCore`:

    load(snapshot)          the graph: a snapshot as the server writes one
                            ({db: datascript's serializable form, schema, built,
                            stats}), as a JSON string or an object
    setLibrary(sources)     the composite components to draw with: {tag: EDN text}
    panes(source, state)    a UI document (its EDN text) in a state ({slot: value})
                            -> its pane tree (co.fwoar.moldable.ui/panes), as an object
    panesJSON(source, state) the same, as a JSON string (what a host bridging
                            strings wants)

  and the command loop (co.fwoar.moldable-native.loop), every argument and
  answer a JSON string:

    gesture(table, tested, presentation, gesture, context)  what the gesture runs, or null
    menu(table, tested, presentation, context, labels)       the menu it raises
    pointerDoc(table, tested, presentation, context, labels) the line said while it is pointed at
    acceptPrompt(prompt, type)                               what to say while an argument is wanted
    run(table, command, given, state)              what running a command does
    applicable(source, objects)                    the document's tested translators
                                                   answered for objects (refs), as
                                                   the server's /api/ui-applicable
    address(table, frame, path)                    the command an address runs, by
                                                   the route table of the frame
                                                   (a UI document's EDN text)

  What an object is, is the framework's own application's (co.fwoar.moldable.objects):
  an entity with an :object/id. An application with objects of its own builds its
  own core, telling the framework what they are.

  Nothing reaches outside: no fetch, no page, no clock. What a component needs from
  elsewhere (a page's text, a search) is a capability its host will answer; until
  then a component that needs one draws as it does wherever the capability is
  missing."
  (:require [co.fwoar.moldable.graph :as g]
            [co.fwoar.moldable.objects :as objects]
            [co.fwoar.moldable-native.loop :as loop]
            [co.fwoar.moldable.routes :as routes]
            [co.fwoar.moldable.ui :as ui]
            [datascript.core :as d]))

(g/adapt! objects/adapter)

(defonce ^:private loaded (atom {:snapshot nil :library {}}))

(defn- as-js [x] (if (string? x) (js/JSON.parse x) x))

(defn ^:export load
  "Take the graph to draw over (see the namespace's doc)."
  [snapshot]
  (let [^js snap (as-js snapshot)]
    (swap! loaded assoc :snapshot {:db     (d/from-serializable (.-db snap))
                                   :built  (.-built snap)
                                   :stats  (js->clj (.-stats snap))
                                   :schema (js->clj (or (.-schema snap) #js {}))})
    nil))

(defn ^:export set-library
  "Take the composite components to draw with: {tag: EDN text}. One that does not
  read or check is left out, as the server's store leaves it out."
  [sources]
  (swap! loaded assoc :library
         (into {}
               (for [[n text] (js->clj (as-js sources))
                     :let [tag (keyword n)
                           c   (try (ui/parse text) (catch :default _ nil))]
                     :when (and c (empty? (ui/check-composite [:ui/components tag] tag c)))]
                 [tag c])))
  nil)

(defn- tree [source state]
  (let [{:keys [snapshot library]} @loaded]
    (ui/panes snapshot (ui/parse source)
              {:library library
               :state   (into {} (for [[k v] (js->clj (as-js (or state #js {})))] [(keyword k) v]))})))

(defn ^:export panes
  "A UI document (its EDN text) in a state -> its pane tree, as an object."
  [source state]
  (clj->js (tree source state)))

(defn ^:export panes-json
  "A UI document (its EDN text) in a state -> its pane tree, as a JSON string."
  [source state]
  (js/JSON.stringify (panes source state)))

(defn- in [s] (js->clj (js/JSON.parse s)))
(defn- out [x] (js/JSON.stringify (clj->js x)))

(defn ^:export gesture
  "JSON strings in, JSON out: what a gesture on a presentation runs (or null), in an
  input context (null: the top level; a type while an argument is accepted)."
  [table tested p g context]
  (out (loop/gesture (in table) (in (or tested "{}")) (in p) g context)))

(defn ^:export menu
  "JSON strings in, JSON out: the menu a presentation raises, in an input context,
  its gestures in the port's words (JSON {gesture words}, or null)."
  [table tested p context labels]
  (out (loop/menu (in table) (in (or tested "{}")) (in p) context (some-> labels in))))

(defn ^:export pointer-doc
  "JSON strings in: the line said while a presentation is pointed at (or null)."
  [table tested p context labels]
  (loop/pointer-doc (in table) (in (or tested "{}")) (in p) context (some-> labels in)))

(defn ^:export accept-prompt
  "What to say while an argument of `type` is wanted."
  [prompt type]
  (loop/accept-prompt prompt type))

(defn ^:export run
  "JSON strings in, JSON out: what running a command does to the state."
  [table command given state]
  (out (loop/run (in table) (in command) (in (or given "{}")) (in (or state "{}")))))

(defn ^:export accepted
  "JSON strings in, JSON out: what a command's sheet gave ({argument text}) -> the
  command to run again (`run` it with \"moldable/accepted\" in what it is given)."
  [table command values]
  (out (loop/accepted (in table) (in command) (in values))))

(defn ^:export accept-panes
  "The view that :accepts a command, drawn over the graph loaded here as a pane
  tree for a sheet -> JSON ({...the tree \"title\" \"args\"}), or null where no view
  accepts it. `supplied` is {argument value} (JSON)."
  [command supplied]
  (let [{:keys [snapshot library]} @loaded]
    (out (ui/accept-panes snapshot library command (in (or supplied "{}")) {}))))

(defn ^:export applicable
  "A UI document (its EDN text) and the objects shown (refs, JSON) -> which of its
  tested translators apply to which ({id {ref answer}}), as JSON: what the server
  answers, asked of the graph loaded here."
  [source objects]
  (out (ui/applicable (:snapshot @loaded) (ui/parse source) (vec (in objects)))))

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
  (out (loop/address (in table) (routes/of-document (ui/parse frame)) path)))

(defn ^:export executed
  "The command table (JSON), the application's frame (its EDN text), a command that
  has run and what it was given (JSON, as `run` takes them) -> where it is shown,
  {\"path\" \"history\"} as JSON, or null where no route is for it."
  [table frame command given]
  (out (loop/executed (in table) (routes/of-document (ui/parse frame)) (in command) (in given))))

(set! (.-moldableCore js/globalThis)
      #js {:load       load
           :setLibrary set-library
           :panes      panes
           :panesJSON  panes-json
           :gesture    gesture
           :menu       menu
           :pointerDoc pointer-doc
           :acceptPrompt accept-prompt
           :run        run
           :accepted   accepted
           :acceptPanes accept-panes
           :applicable applicable
           :inherit    inherit
           :address    address
           :executed   executed})

import Foundation
import JavaScriptCore
import os

/// The core, in JavaScriptCore: the framework's portable code compiled into one
/// script (co.fwoar.moldable-native.core), so what a pane tree is and what a gesture
/// runs are decided by the same code as on the server and in the browser — never by
/// Swift written beside it.
///
/// Everything crosses the bridge as JSON text. The engine starts with the first call, on the
/// thread that makes it, in a JavaScript machine of its own. It is nobody's to share: a
/// session's is given to its `CoreRoom`, which alone calls it, on the thread it has for it.
public final class Core {
    public struct Failure: Error, CustomStringConvertible {
        public var description: String
    }
    /// What the application's core asks of its port: a function given a string (or
    /// nothing) -> a string, or nil for null. Called on the thread the core draws on.
    public typealias Host = @Sendable (String?) -> String?

    /// The engine once it has started.
    private struct Engine {
        let context: JSContext
        let api: JSValue
        let thrown: Thrown
    }
    /// What the script last threw.
    private final class Thrown { var text: String? }

    let script: @Sendable () throws -> String
    private(set) var host: [String: Host]
    private var engine: Result<Engine, any Error>?
    private var lastTable: (table: JSON, text: String)?

    /// The script `../build.sh` compiles, as this package carries it.
    public static func bundledScript() throws -> String {
        guard let url = Bundle.module.url(forResource: "moldable-core", withExtension: "js") else {
            throw Failure(description: "the core's script is missing from the package (run libs/moldable-native/build.sh)")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// A core that runs `script` (the framework's own, or an application's), read and
    /// evaluated at the first call; `host`: what it may ask of its port, by name
    /// (`provide`). Where the script cannot be read or run, every call says so.
    public init(script: @escaping @Sendable () throws -> String = { try Core.bundledScript() }, host: [String: Host] = [:]) {
        self.script = script
        self.host = host
    }

    /// Load the graph and the components a copy keeps.
    func load(_ copy: OfflineCache.Copy) -> Result<Void, Failure> {
        Result {
            try load(snapshot: copy.snapshot)
            try setLibrary(copy.library)
        }
        .mapError { Failure(description: plainly($0)) }
    }

    private func started() throws -> Engine {
        if let engine { return try engine.get() }
        let made = Result { try start() }
        engine = made
        return try made.get()
    }

    private func start() throws -> Engine {
        guard let machine = JSVirtualMachine(),
            let context = JSContext(virtualMachine: machine)
        else { throw Failure(description: "no JavaScript context") }
        let thrown = Thrown()
        context.exceptionHandler = { _, exception in thrown.text = exception?.toString() ?? "an exception" }
        let script = try script()
        let start = ContinuousClock.now
        let interval = Core.signposter.beginInterval("evaluate", id: Core.signposter.makeSignpostID())
        context.evaluateScript(script)
        Core.signposter.endInterval("evaluate", interval)
        MainThreadWatch.note("core evaluate", since: start)
        if let failure = thrown.text { throw Failure(description: "the core's script failed: \(failure)") }
        guard let api = context.objectForKeyedSubscript("moldableCore"), api.isObject, !api.isUndefined else {
            throw Failure(description: "the core's script left no moldableCore")
        }
        for (name, answer) in host { Core.provide(name, answer, in: context) }
        return Engine(context: context, api: api, thrown: thrown)
    }

    /// Each call into the core is an interval (subsystem co.fwoar.moldable, category core;
    /// Instruments' os_signpost track), named by the call: what loading the graph, drawing
    /// a tree or answering a gesture costs on the device.
    static let signposter = OSSignposter(subsystem: "co.fwoar.moldable", category: "core")

    private func call(_ name: String, _ args: [Any]) throws -> JSValue {
        let engine = try started()
        guard engine.api.hasProperty(name) else {
            throw Failure(
                description: "this app was built with a core older than its code (it has no “\(name)”): build the core again, then the app")
        }
        engine.thrown.text = nil
        let start = ContinuousClock.now
        let interval = Core.signposter.beginInterval("call", id: Core.signposter.makeSignpostID(), "\(name, privacy: .public)")
        let result = engine.api.invokeMethod(name, withArguments: args)
        Core.signposter.endInterval("call", interval)
        MainThreadWatch.note("core \(name)", since: start)
        if let thrown = engine.thrown.text { throw Failure(description: "\(name): \(thrown)") }
        guard let result else { throw Failure(description: "\(name): no answer") }
        return result
    }

    private func json(_ name: String, _ args: [Any]) throws -> JSON {
        guard let text = try string(name, args) else { return .null }
        return try JSON.parse(text)
    }

    private func string(_ name: String, _ args: [Any]) throws -> String? {
        let value = try call(name, args)
        return value.isNull || value.isUndefined ? nil : value.toString()
    }

    private func bool(_ name: String, _ args: [Any]) throws -> Bool {
        try call(name, args).toBool()
    }

    /// Answer the core's host object (`moldableHost`): its function `name`, given a
    /// string (or nothing) -> a string, or nil for null. What an application's core asks
    /// of its port (the wiki's: a page's text, from the offline copy) is answered here;
    /// the core calls it while it draws, on the thread it draws on.
    public func provide(_ name: String, _ answer: @escaping Host) {
        host[name] = answer
        if case .success(let engine)? = engine { Core.provide(name, answer, in: engine.context) }
    }

    private static func provide(_ name: String, _ answer: @escaping Host, in context: JSContext) {
        let host: JSValue
        if let kept = context.objectForKeyedSubscript("moldableHost"), kept.isObject {
            host = kept
        } else {
            host = JSValue(newObjectIn: context)
            context.setObject(host, forKeyedSubscript: "moldableHost" as NSString)
        }
        let block: @convention(block) (JSValue?) -> Any = { arg in
            answer(arg.flatMap { $0.isString ? $0.toString() : nil }) ?? NSNull()
        }
        host.setObject(block, forKeyedSubscript: name as NSString)
    }

    /// What the application's core offers its port beyond the framework's own (its
    /// `offer!`: the wiki's formula as MathML), given strings -> its answer, or nil
    /// where it offers nothing by that name.
    public func offered(_ name: String, _ args: [String]) throws -> String? { try string("offered", [name] + args) }

    /// The graph to draw over: a snapshot as the server writes one ({db, schema}).
    public func load(snapshot: String) throws { _ = try string("load", [snapshot]) }

    /// The composite components to draw with: tag -> EDN text.
    public func setLibrary(_ sources: [String: String]) throws {
        _ = try string("setLibrary", [JSON.object(sources.mapValues(JSON.string)).serialized])
    }

    /// A UI document (its EDN text) in a state -> its pane tree; with the frame's EDN
    /// text, as the frame shows it (with the command tables of the panes it is put in).
    public func panes(source: String, state: JSON = [:], frame: String? = nil) throws -> PaneTree {
        PaneTree(try json("panesJSON", [source, state.serialized, frame ?? ""]))
    }

    // A view an inspector left pending (`"pending"` in its entry, and no `"pane"`): what
    // is to be done for it, and its pane made — `drawn` the UI it is in (`DrawnUI.json`).

    /// {"view" "objects"} where its pane is kept, {"request": {"path" "body"}} to be
    /// posted to the store, or {"draw": true} (`viewDrawn`); `.null` where nothing is pending.
    public func viewAsked(in drawn: JSON, _ entry: JSON) throws -> JSON {
        try json("viewAsked", [drawn.serialized, entry.serialized])
    }

    /// The store's answer to that request -> {"view" "objects"}, or `.null`.
    public func viewAnswered(in drawn: JSON, _ entry: JSON, _ answer: JSON) throws -> JSON {
        try json("viewAnswered", [drawn.serialized, entry.serialized, answer.serialized])
    }

    /// The view made over the graph loaded (`drawn` says the UI's "source") -> the same.
    public func viewDrawn(in drawn: JSON, _ entry: JSON) throws -> JSON {
        try json("viewDrawn", [drawn.serialized, entry.serialized])
    }

    /// What a gesture ("select", "describe", "menu") on a presentation runs:
    /// {"command" "translator" "doc" ["result"]}, or nil when nothing applies. In an
    /// input context (`accepting`: the type of an argument wanted), what answers it:
    /// "result" is the object to give.
    public func gesture(
        table: JSON, tested: JSON = [:], on presentation: JSON, _ gesture: String, accepting: String? = nil
    ) throws -> JSON? {
        let hit = try json(
            "gesture",
            [written(table), tested.serialized, presentation.serialized, gesture, accepting.map { $0 as Any } ?? NSNull()])
        return hit.isNull ? nil : hit
    }

    /// What dropping one presentation on another runs: {"command" "doc" …}, or nil
    /// where the target is no place to drop it.
    public func dropHit(table: JSON, tested: JSON = [:], dragged: JSON, onto target: JSON) throws -> JSON? {
        let hit = try json("dropHit", [written(table), tested.serialized, dragged.serialized, target.serialized])
        return hit.isNull ? nil : hit
    }

    /// Might something be dropped on this presentation (a drop translator names one of
    /// its types)?
    public func dropTarget(table: JSON, _ presentation: JSON) throws -> Bool {
        try bool("dropTarget", [written(table), presentation.serialized])
    }

    /// The menu a presentation raises: [{"command" "label" ["gesture"] …}], best first,
    /// each entry's gesture in the port's words (`words`: {gesture words}).
    public func menu(
        table: JSON, tested: JSON = [:], on presentation: JSON, accepting: String? = nil, words: JSON? = nil
    ) throws -> [JSON] {
        try json(
            "menu",
            [
                written(table), tested.serialized, presentation.serialized,
                accepting.map { $0 as Any } ?? NSNull(), words.map { $0.serialized as Any } ?? NSNull(),
            ]
        ).array ?? []
    }

    /// The line said while a presentation is pointed at (hovered, or held): its type and
    /// what each gesture would do, in the port's words -> nil when nothing applies.
    public func pointerDoc(
        table: JSON, tested: JSON = [:], on presentation: JSON, accepting: String? = nil, words: JSON? = nil
    ) throws -> String? {
        try string(
            "pointerDoc",
            [
                written(table), tested.serialized, presentation.serialized,
                accepting.map { $0 as Any } ?? NSNull(), words.map { $0.serialized as Any } ?? NSNull(),
            ])
    }

    /// All a port draws by, for the presentations of a tree and the commands its gadgets are
    /// written with, in one call: {"presentations" [{"select" "describe" "menu" "line"
    /// "drops"}] "commands" [whether each may be run now]}, each in its order
    /// (`gesture`, `menu`, `pointerDoc`, `dropTarget`, `enabled`).
    func answers(table: JSON, basis: Interaction.Basis, presentations: [JSON], commands: [JSON]) throws -> JSON {
        try json(
            "answers",
            [
                written(table), basis.tested.serialized, basis.state.serialized, basis.accepting.map { $0 as Any } ?? NSNull(),
                basis.words.serialized,
                JSON.array(presentations).serialized, JSON.array(commands).serialized,
            ])
    }

    /// A command table's text: every call names one, the same one until another tree is shown.
    private func written(_ table: JSON) -> String {
        if let lastTable, lastTable.table == table { return lastTable.text }
        let text = table.serialized
        lastTable = (table, text)
        return text
    }
}

// MARK: - A tool's mode, and the designer, which is one

extension Core {
    /// The command table in force while a tool is shown (`co.fwoar.moldable-native.loop/in-mode`):
    /// the tool's commands ("commands" of its `mode`) over the rest.
    public func inMode(table: JSON, mode: JSON) throws -> JSON { try json("inMode", [table.serialized, mode.serialized]) }

    /// The tested answers in force then: whether a tool's own command applies is the tool's
    /// to say ("holds").
    public func modeTested(_ tested: JSON, mode: JSON) throws -> JSON {
        try json("modeTested", [tested.serialized, mode.serialized])
    }

    /// `run` while a tool is shown: a command of its own runs on the state of its mode, and
    /// the answer says so ("mode": true); any other as it would.
    public func run(table: JSON, command: JSON, given: JSON = [:], state: JSON, tested: JSON = [:], mode: JSON) throws -> JSON {
        try json(
            "runInMode",
            [written(table), command.serialized, given.serialized, state.serialized, tested.serialized, mode.serialized])
    }

    /// What is to be read to open the designer at its address
    /// (`co.fwoar.moldable-native.designer/opening`), or nil where it designs nothing.
    func designerOpening(_ address: String) throws -> JSON? {
        let opening = try json("designerOpening", [address])
        return opening.isNull ? nil : opening
    }

    /// The designer begun on what was read -> as `designerStep` answers.
    func designerOpened(_ opening: JSON, _ answers: JSON) throws -> JSON {
        try json("designerOpened", [opening.serialized, answers.serialized])
    }

    /// A command of the designer's run, its frame's state as the loop left it (nil: as it
    /// was) -> {"shown" "effects" ["canvas"]} (`co.fwoar.moldable-native.designer`).
    func designerStep(_ command: JSON, frame: JSON?) throws -> JSON {
        try json("designerStep", [command.serialized, frame.map { $0.serialized as Any } ?? NSNull()])
    }
}

// MARK: - The command loop, addresses, sheets

extension Core {
    /// What to say while an argument of `type` is wanted (pointed at).
    public func acceptPrompt(_ prompt: String, type: String) throws -> String {
        try string("acceptPrompt", [prompt, type]) ?? prompt
    }

    /// Which of a document's tested translators (a `:when` or `:value` query) apply to
    /// which objects (refs): {id {ref answer}}, as the server's /api/ui-applicable
    /// answers, asked of the graph loaded here.
    public func applicable(source: String, objects: [String]) throws -> JSON {
        try json("applicable", [source, JSON.array(objects.map(JSON.string)).serialized])
    }

    /// The same, given the state the UI is in ({slot value}): the answer also says which
    /// of the document's commands that have a `:when` apply in it ("commands": {name true}).
    public func applicable(source: String, objects: [String], state: JSON, frame: String? = nil) throws -> JSON {
        try json(
            "applicable",
            [source, JSON.array(objects.map(JSON.string)).serialized, JSON.object(state.object ?? [:]).serialized, frame ?? ""])
    }

    /// A command table that inherits from another: the child's (a view's) over the
    /// parent's (its frame's) — its commands and translators first, then the parent's.
    public func inherit(parent: JSON?, child: JSON?) throws -> JSON {
        try json("inherit", [(parent ?? .null).serialized, (child ?? .null).serialized])
    }

    /// What an address (a decoded path, no fragment) runs, by the route table of the
    /// application's frame (a UI document's EDN text) -> [name arg ...], or nil.
    public func address(table: JSON, frame: String, path: String) throws -> JSON? {
        let command = try json("address", [written(table), frame, path])
        return command.isNull ? nil : command
    }

    /// The UI document a command shows, where it is the router's `show-ui`: the one
    /// it names, or the list of the UIs where it names none; nil for any other.
    public func document(shownBy command: JSON) throws -> String? {
        try json("document", [command.serialized]).string
    }

    /// Where a command that has run is shown, by the frame's route table ->
    /// {"path" "history"}, or nil where no route is for it.
    public func executed(table: JSON, frame: String, command: JSON, given: JSON = [:]) throws -> JSON? {
        let at = try json("executed", [written(table), frame, command.serialized, given.serialized])
        return at.isNull ? nil : at
    }

    /// What is being shown at an address (a decoded path), as the frame's `:router`
    /// provides it live (its `:current`: `co.fwoar.moldable-native.loop/current`) ->
    /// the rows [[key, kind, path] ...], the most particular first: one keyed by the
    /// page's ref, one `ui:<name>` where a UI is shown, one `route:<part>`. What
    /// follows the router marks its own entry by these keys.
    public func current(table: JSON, frame: String, path: String) throws -> [[JSON]] {
        (try json("current", [written(table), frame, path]).array ?? []).compactMap(\.array)
    }

    /// The commands of a table that take a place in a toolbar
    /// (`co.fwoar.moldable-native.loop/toolbar`) -> the rows [[command, group, label,
    /// title, symbol, gated, key, other-key] ...] of a `:commands` component's live `:toolbar`.
    public func toolbar(table: JSON) throws -> [[JSON]] {
        (try json("toolbar", [written(table)]).array ?? []).compactMap(\.array)
    }

    /// Run a command: {"state" "changed" "effects"} (the effects left for the host);
    /// or what it lacks — {"asking" {"command" "doc" "args"}} (a sheet of all its
    /// arguments), {"wanting" {"arg" "type" "index" "doc" "naming" ["default"]}} (an
    /// object to point at, or to name in the sheet "naming" says to ask; "default": the
    /// presentation last pointed at that fits, to offer),
    /// {"confirming" {"question" "doc" "values"}} — or {"unknown" name}; or, for a
    /// command that is not enabled (an operation the session lacks, a `:when` that
    /// does not hold by `tested`'s answers), {"disabled" {"command" "doc"}}.
    public func run(table: JSON, command: JSON, given: JSON = [:], state: JSON, tested: JSON = [:]) throws -> JSON {
        try json(
            "run", [written(table), command.serialized, given.serialized, state.serialized, tested.serialized])
    }

    /// The commands of a table that may not be run now, by name
    /// (`co.fwoar.moldable-native.loop/disabled`): what a port draws disabled, or not
    /// at all — a gadget, a menu's entry, a toolbar's item.
    /// `state`: what the slots hold — a command about what a slot holds (an argument it
    /// takes from the slot, its `:when` asking about that object) is answered for it.
    public func disabled(table: JSON, tested: JSON = [:], state: JSON = [:]) throws -> Set<String> {
        Set(
            (try json("disabled", [written(table), tested.serialized, state.serialized]).array ?? [])
                .compactMap(\.string))
    }

    /// The keys pressed with no modifier that run a command now, while nothing is typed
    /// into ({key: command name}; `co.fwoar.moldable-native.loop/bare-keys`): a character,
    /// or a key the framework names ("Home", "End", "PageUp", "PageDown"). What a port's
    /// key monitor reads to say a press is a command's; a port writes no key of its own.
    public func bareKeys(table: JSON, tested: JSON = [:], state: JSON = [:]) throws -> [String: String] {
        (try json("bareKeys", [written(table), tested.serialized, state.serialized]).object ?? [:]).compactMapValues(\.string)
    }

    /// What each command the toolbar presents as "choices" offers, by name
    /// (`co.fwoar.moldable-native.api/choices`): the menu of the view that :edits its one
    /// argument's kind, drawn over the graph loaded here, beginning on the value the state's
    /// slot of the argument's name holds. A command left out is drawn as a button, and asks
    /// for its value in its sheet.
    public func choices(table: JSON, state: JSON = [:]) throws -> [String: Choices] {
        (try json("choices", [written(table), state.serialized]).object ?? [:]).compactMapValues(Choices.init(json:))
    }

    /// Why each command this session was not given the operations for may not be run, by
    /// name (`co.fwoar.moldable-native.loop/withheld`): said where it is drawn disabled.
    /// Given the answers and the state, why each disabled command is: what would enable it.
    public func withheld(table: JSON, tested: JSON? = nil, state: JSON = [:]) throws -> [String: String] {
        let args: [Any] = tested.map { [written(table), $0.serialized, state.serialized] } ?? [written(table)]
        return (try json("withheld", args).object ?? [:]).compactMapValues(\.string)
    }

    /// Whether a command as it is written (`command`: [name, arg …]) may be run now: as
    /// `disabled` says of its name, except that one whose `:when` is about an object it
    /// is given is answered for the object it is written with — a gadget's own command,
    /// asked with what the gadget gives it. `given`: what its arguments' names stand for.
    public func enabled(
        table: JSON, tested: JSON = [:], command: JSON, given: JSON = [:], state: JSON = [:]
    ) throws -> Bool {
        try bool(
            "enabledCommand",
            [written(table), tested.serialized, command.serialized, given.serialized, state.serialized])
    }

    /// Every command of `table` offered by name, narrowed to what was typed (`text`:
    /// every word of it in the command's name, what it does or its label) ->
    /// [{"command" "doc" ["key"] "args"}], the first what accepting the text runs: what
    /// a palette lists, as the browser's does (its keys read in Apple's signs). None
    /// that may not be run now, by `tested`'s answers, is among them.
    public func palette(table: JSON, text: String = "", tested: JSON = [:]) throws -> [JSON] {
        try json("palette", [written(table), text, true, tested.serialized]).array ?? []
    }

    /// The row of a palette's list selected after a step through it (`by`: +1 down, -1
    /// up) from the one selected now (nil: none) among `count` rows — nil where there
    /// are none. From none, down is the first and up the last; past an end it goes
    /// round, as the browser's arrow keys do.
    public func paletteStep(count: Int, selected: Int?, by: Int) throws -> Int? {
        try string("paletteStep", [count, selected.map { $0 as Any } ?? NSNull(), by]).flatMap(Int.init)
    }

    /// Of what a field that completes offers (`options`: [{"value" "text"}]), those that
    /// fit what was typed — every word of it in the option's value or in what it is
    /// called; what it is, then what begins with it, first — at most `limit` of them
    /// (nil: the framework's), and how many fit: what a searchable picker lists, found
    /// as the store finds them for the browser's field.
    public func completions(options: JSON, text: String, limit: Int? = nil) throws -> (options: [JSON], total: Int) {
        let out = try json("completions", [options.serialized, text, limit.map { $0 as Any } ?? NSNull()])
        return (out["options"]?.array ?? [], Int(out["total"]?.number ?? 0))
    }

    /// The history of presentations as the core holds it: what was last pointed at —
    /// what a command was run on, what answered an argument — the newest first. `run`
    /// keeps it, and offers an object a command lacks from it ("wanting"'s "default").
    public func presented() throws -> [JSON] { try json("presented", []).array ?? [] }

    /// What a command's sheet gave ({argument text}) -> the command to run again, as the
    /// browser's command loop makes it.
    public func accepted(table: JSON, command: JSON, values: [String: String]) throws -> JSON {
        try json("accepted", [written(table), command.serialized, JSON.object(values.mapValues(JSON.string)).serialized])
    }

    /// What of a view that accepted its command where it stands is cleared, by what became
    /// of the command (`outcome`: "done", "shown", or anything else: nothing), given the
    /// live names of its acceptors and fields and what its files views held ({live
    /// [name]}) -> {"release": {live: [name]}, "clear": [live]} — the framework's decision
    /// (interact/accepted-clears), the browser's too.
    public func acceptedClears(outcome: String, clears: [String], held: [String: [String]]) throws -> JSON {
        try json(
            "acceptedClears",
            [
                outcome, JSON.array(clears.map(JSON.string)).serialized,
                JSON.object(held.mapValues { .array($0.map(JSON.string)) }).serialized,
            ])
    }

    /// A newer drawing of what is shown has come that nobody asked for (the server's after
    /// the device's own, after a rebuild of its graph) -> {"do": "keep" | "draw" | "note"},
    /// and for a note its words, the command its gadget names and that gadget's label:
    /// the framework's decision (interact/underneath, facts#8d71877c), the browser's too.
    /// `same` nil: not known.
    public func underneath(shown: Bool, whole: Bool, same: Bool?) throws -> JSON {
        var said: [String: JSON] = ["shown": .bool(shown), "whole": .bool(whole)]
        if let same { said["same"] = .bool(same) }
        return try json("underneath", [JSON.object(said).serialized])
    }

    /// What the sheet naming a wanted object gave ({argument text}; `naming` is what
    /// the command loop said to ask) -> the object to give the command, or nil where
    /// its field was left empty: it is still to be pointed at.
    public func named(naming: JSON, values: [String: String]) throws -> JSON? {
        let object = try json("named", [naming.serialized, JSON.object(values.mapValues(JSON.string)).serialized])
        return object.isNull ? nil : object
    }

    /// Prepare a sheet's title, `reads` ({arg live-name}), initial `live` gadget state —
    /// a gadget that remembers beginning on what `remembered` ({name value}) holds for
    /// it — and `remember` ({live-name name}): what to keep when the sheet is accepted.
    public func prepareSheet(asking: JSON, view: JSON?, remembered: [String: String] = [:]) throws -> JSON {
        try json(
            "prepareSheet",
            [
                asking.serialized, view.map { $0.serialized as Any } ?? NSNull(),
                JSON.object(remembered.mapValues(JSON.string)).serialized,
            ])
    }

    /// Splice `value` into `command` at 0-based argument `index`.
    public func give(command: JSON, index: Int, value: JSON) throws -> JSON {
        try json("give", [command.serialized, index, value.serialized])
    }

    /// Classify and parse an `href` for session navigation -> `{"anchor"}` | `{"external"}` |
    /// `{"path", "shown", "query", ["fragment"]}`, or nil.
    public func parseAddress(_ href: String) throws -> JSON? {
        let parsed = try json("parseAddress", [href])
        return parsed.isNull ? nil : parsed
    }

    /// Encode non-nil state slots as a canonical query string.
    public func stateQuery(_ state: JSON) throws -> String {
        try string("stateQuery", [state.serialized]) ?? ""
    }

    /// Pure reducer step over navigation history `{"address", "back", "forward"}`.
    public func historyStep(state: JSON, op: JSON) throws -> JSON? {
        let next = try json("historyStep", [state.serialized, op.serialized])
        return next.isNull ? nil : next
    }

    /// The view that :accepts a command, drawn over the graph loaded here: its pane tree
    /// with "title" and "args" ({argument live-name}), or nil where no view accepts it.
    /// Given what the command loop said it lacks (`asking`), a command no view accepts
    /// has the sheet its signature makes: a field for each argument. Given the document
    /// the command is run in (`source`, its EDN text), an argument whose type only that
    /// document declares is asked for by the view that accepts one of its supertypes —
    /// as the server does for the document a request names.
    public func acceptPanes(command: String, supplied: JSON, asking: JSON? = nil, source: String? = nil) throws -> JSON? {
        var args: [Any] = [command, supplied.serialized]
        if let specs = Self.specs(of: asking) {
            args += [specs.serialized, asking?["doc"]?.string ?? command]
            // the document the command is run in: its text (its types), and its name (a
            // view that accepts its own command)
            let ui = asking?["ui"]?.string
            if source != nil || ui != nil { args.append(source ?? "") }
            if let ui { args.append(ui) }
        }
        let tree = try json("acceptPanes", args)
        return tree.isNull ? nil : tree
    }

    /// The view that :edits a kind of value, drawn over the graph loaded here: its pane
    /// tree with "title" and "value" (the live name the edited value is read under), or
    /// nil where no view a port can draw edits that kind. `value` is the value as it
    /// stands, as written.
    public func editPanes(kind: String, value: String? = nil) throws -> JSON? {
        let tree = try json("editPanes", value.map { [kind, $0] } ?? [kind])
        return tree.isNull ? nil : tree
    }

    /// A grid gadget's rows as written (EDN text), made of its columns (the gadget's)
    /// and each row's cells as the text in their boxes: a cell of a column of data is
    /// what its text reads as, empty cells at a row's end and empty rows are left out.
    public func gridValue(columns: JSON, rows: [[String]]) throws -> String {
        try string("gridValue", [columns.serialized, JSON.array(rows.map { .array($0.map(JSON.string)) }).serialized]) ?? "[]"
    }

    /// A command's signature as the sheet's maker takes it — [[argument, type] ...], a
    /// value that says its kind as [argument, "any", kind] (it is asked for through the
    /// view that :edits that kind; a value of the attribute another argument names says
    /// `{"of": argument}` there) — from what the command loop said it lacks
    /// ({"args" [{"arg" "type" "is"}]}); nil where there is none.
    public static func specs(of asking: JSON?) -> JSON? {
        let specs: [JSON] = (asking?["args"]?.array ?? []).compactMap { field in
            guard let arg = field["arg"]?.string, let type = field["type"]?.string else { return nil }
            // (a kind is a name, or {"of": argument}: a value of the attribute that names)
            if let kind = field["is"], !kind.isNull { return .array([.string(arg), .string(type), kind]) }
            return .array([.string(arg), .string(type)])
        }
        return specs.isEmpty ? nil : .array(specs)
    }
}

extension Session {
    /// Answer what the core asks of its port (`Core.provide`).
    public func provide(_ name: String, _ answer: @escaping Core.Host) { room.provide(name, answer) }
}

/// What a command presented as "choices" offers (`Core.choices`): the values its argument
/// may take, each with what it is called, and the one it stands at.
public struct Choices: Sendable, Equatable {
    public struct Option: Sendable, Equatable {
        public let value: String
        public let text: String
    }

    public let options: [Option]
    /// The value it stands at, where it is one of `options`.
    public let value: String?

    init?(json: JSON) {
        let options = (json["options"]?.array ?? []).compactMap { o -> Option? in
            guard let value = o["value"]?.string else { return nil }
            return Option(value: value, text: o["text"]?.string ?? value)
        }
        guard !options.isEmpty else { return nil }
        self.options = options
        self.value = json["value"]?.string.flatMap { v in options.contains { $0.value == v } ? v : nil }
    }
}

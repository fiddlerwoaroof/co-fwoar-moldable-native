import Foundation

// MARK: - Gestures and the input context

/// A command's arguments asked for in a sheet (the command loop's "asking"): the view
/// that accepts the command (`tree`, its gadgets holding what they provide under the
/// names in `reads`), or — where none does — a field for each argument. Accepted, what
/// it holds is the command's arguments; an object left empty is then pointed at.
public struct Asking: Sendable {
    /// One argument: its name, its type, and what the command already has for it.
    public struct Field: Hashable, Sendable {
        public let arg: String
        public let type: String
        public let value: String?
    }
    public let command: JSON
    public let given: [String: JSON]
    /// What the command does: the sheet's accepting button says it.
    public let doc: String
    public let title: String
    public let fields: [Field]
    /// The accepting view's pane tree, or nil: a field for each argument.
    public let tree: PaneTree?
    /// argument -> the live name its value is read from (each field's own name, its
    /// argument's, where there is no view).
    public let reads: [String: String]
    /// live name -> the name its choice is kept under once the sheet is accepted (a
    /// gadget that remembers: a menu beginning on what was chosen the last time).
    var remembers: [String: String] = [:]
    let fromAddress: Bool
    /// Whether it asks for the one object wanted (named instead of pointed at): what
    /// it gives answers that argument, and cancelled the object is still pointed at.
    var naming = false
    /// What the command loop said it lacks, as it was asked with: the sheet is made
    /// again from it when a field that decides how another is asked for has changed.
    var asked: JSON = .null
    /// live name -> what it held when the sheet was made, for each gadget that says
    /// it decides how another of the sheet's values is asked for ("decides": the
    /// attribute a value is of).
    var decided: [String: String] = [:]
}

/// What gadgets that remember were last left holding, kept on the device between
/// launches: a menu's last choice, by the name its gadget gives.
@MainActor
public enum Remembered {
    /// Where it is kept; a test gives its own.
    public static var store: UserDefaults = .standard
    private static let key = "moldable.remembered"

    public static var all: [String: String] {
        (store.dictionary(forKey: key) ?? [:]).compactMapValues { $0 as? String }
    }

    public static func keep(_ name: String, _ value: String) {
        var held = all
        held[name] = value
        store.set(held, forKey: key)
    }
}

/// A command's question, asked before it runs (its :confirm): of what it was given.
public struct Confirming: Sendable {
    public let question: String
    public let doc: String
    public let values: [String]
    let command: JSON
    let given: [String: JSON]
    let fromAddress: Bool
}

/// An argument a command wants (the command loop's "wanting"): what it is for and of
/// what type, and the command to run again once it is given.
public struct Wanted: Equatable, Sendable {
    public let command: JSON
    public let given: [String: JSON]
    public let arg: String
    public let type: String
    /// Its place among the command's arguments (from 0).
    public let index: Int
    /// What the command does, and what to say while the argument is wanted.
    public let doc: String
    public let prompt: String
    let fromAddress: Bool
    /// What to ask in a sheet to have the object named instead of pointed at (the
    /// command loop's: one field, the argument's), or nil for a value.
    var naming: JSON?
    /// The presentation last pointed at that can be what is wanted (the command loop's
    /// "default", from its history of presentations), or nil: offered, and given as
    /// one pointed at is only when the person takes it (`takeOffered`).
    public var offered: JSON?

    /// What the object offered is called: its title, else its ref.
    public var offeredTitle: String? {
        guard let offered else { return nil }
        return offered["title"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? offered["object"]?.string
    }

    /// Whether it is a plain value (asked for in a sheet) rather than an object
    /// (pointed at).
    public var isValue: Bool { type == "any" }
}

extension Session {
    /// The gestures' words on this platform: a click and a right click, with ⌥ for
    /// describe, on the Mac; a tap and a long press on a touch screen, where describe
    /// has no gesture of its own and is in the menu.
    public nonisolated static var platformWords: JSON {
        #if os(macOS)
        ["select": "click", "describe": "⌥-click", "menu": "right-click"]
        #else
        ["select": "tap", "menu": "long press"]
        #endif
    }

    /// The type of the object being pointed at for a wanted argument, or nil.
    public var accepting: String? { wanted.flatMap { $0.isValue ? nil : $0.type } }

    private func remembered(_ key: String, _ ask: () throws -> JSON?) -> JSON? {
        let full = "\(key)|\(accepting ?? "")|\(gestureWords.serialized)"
        if let kept = answers[full] { return kept.isNull ? nil : kept }
        let answer = (try? ask()) ?? nil
        answers[full] = answer ?? .null
        return answer
    }

    /// What a gesture on a presentation would run: {"command" "doc" ["result"]}, or nil
    /// when it is not sensitive to it — in the input context: what answers the
    /// argument wanted.
    public func hit(_ gesture: String, on presentation: JSON) -> JSON? {
        guard let table = commandTable else { return nil }
        return remembered("\(gesture)|\(presentation.serialized)") {
            try core.gesture(table: table, tested: applying, on: presentation, gesture, accepting: accepting)
        }
    }

    /// Whether something might be dropped on a presentation: where a drop is offered.
    public func dropTarget(_ presentation: JSON) -> Bool {
        guard let table = commandTable else { return false }
        return remembered("drop-target|\(presentation.serialized)") {
            .bool((try? core.dropTarget(table: table, presentation)) ?? false)
        }?.bool ?? false
    }

    /// What dropping `dragged` on `target` would run: {"command" "doc"}, or nil.
    public func dropHit(_ dragged: JSON, onto target: JSON) -> JSON? {
        guard let table = commandTable else { return nil }
        return try? core.dropHit(table: table, tested: applying, dragged: dragged, onto: target)
    }

    /// One presentation dropped on another: the drop translator's command, run with
    /// what was dragged as "object" and what it was dropped on as "target" -> whether
    /// anything applied (nothing runs while an argument is pointed at).
    @discardableResult
    public func drop(_ dragged: JSON, onto target: JSON, given extra: [String: JSON] = [:]) async -> Bool {
        guard wanted == nil, let command = dropHit(dragged, onto: target)?["command"] else { return false }
        await run(command, given: extra.merging(["object": dragged, "target": target]) { _, new in new })
        return true
    }

    /// What a gesture on a presentation would run, in words.
    public func pointerDoc(_ gesture: String, on presentation: JSON) -> String? {
        hit(gesture, on: presentation)?["doc"]?.string
    }

    /// The line said while a presentation is pointed at (hovered, or held): its type and
    /// what each gesture would do, in this platform's words.
    public func pointerLine(on presentation: JSON) -> String? {
        guard let table = commandTable else { return nil }
        return remembered("line|\(presentation.serialized)") {
            try core.pointerDoc(table: table, tested: applying, on: presentation, accepting: accepting, words: gestureWords)
                .map(JSON.string)
        }?.string
    }

    /// The menu a presentation raises (a right click, a long press, or a click where
    /// select does nothing): one entry per command a translator offers.
    public func menu(for presentation: JSON) -> [JSON] {
        guard let table = commandTable else { return [] }
        return remembered("menu|\(presentation.serialized)") {
            .array(try core.menu(table: table, tested: applying, on: presentation, accepting: accepting, words: gestureWords))
        }?.array ?? []
    }

    /// A gesture on a presentation: at the top level, run what the best translator for
    /// it offers; while an object is wanted, answer it with what the translator gives.
    public func gesture(_ gesture: String, on presentation: JSON, given extra: [String: JSON] = [:]) async {
        guard let hit = hit(gesture, on: presentation) else { return }
        if accepting != nil {
            await answer(hit["result"] ?? presentation)
        } else if let command = hit["command"] {
            await run(command, given: extra.merging(["object": presentation]) { a, _ in a })
        }
    }

    /// A menu entry chosen: its command, on the presentation the menu was raised on (an
    /// entry in the input context answers the argument instead).
    public func choose(_ item: JSON, on presentation: JSON, given extra: [String: JSON] = [:]) async {
        if accepting != nil {
            await answer(item["result"] ?? presentation)
        } else if let command = item["command"] {
            await run(command, given: extra.merging(["object": presentation]) { _, object in object })
        }
    }

    /// The command loop wants an argument: point at it, or ask for it.
    func want(_ wanting: JSON, command: JSON, given: [String: JSON], fromAddress: Bool) {
        let arg = wanting["arg"]?.string ?? "argument"
        let type = wanting["type"]?.string ?? "any"
        let doc = wanting["doc"]?.string ?? command[0]?.string ?? ""
        let prompt = type == "any" ? "\(doc): \(arg)" : ((try? core.acceptPrompt("\(doc): \(arg)", type: type)) ?? doc)
        wanted = Wanted(
            command: command, given: given, arg: arg, type: type, index: Int(wanting["index"]?.number ?? 0),
            doc: doc, prompt: prompt, fromAddress: fromAddress, naming: type == "any" ? nil : wanting["naming"],
            offered: type == "any" ? nil : wanting["default"])
        answers = [:]
        notice = nil
    }

    /// The object pointed at answers the argument wanted: the command runs again with it.
    public func answer(_ object: JSON) async {
        guard let wanted, !wanted.isValue else { return }
        let key = "accepted:\(wanted.arg)"
        await give(.string(key), given: wanted.given.merging([key: object]) { _, new in new })
    }

    /// The object offered for the argument wanted — the last pointed at that fits — is
    /// taken: it answers the argument as one pointed at does.
    public func takeOffered() async {
        guard let offered = wanted?.offered else { return }
        await answer(offered)
    }

    /// The palette is opened: every command by name (the effect of `command-palette`).
    /// Not while an object is pointed at or a sheet is asking.
    func openPalette() {
        guard wanted == nil, asking == nil, confirming == nil else { return }
        paletteOpen = true
    }

    /// The palette is closed with nothing chosen.
    public func closePalette() { paletteOpen = false }

    /// What the palette lists for what was typed: the commands of the table in force
    /// offered by name, as the command loop finds them (the first is what accepting the
    /// text runs).
    public func paletteEntries(_ text: String = "") -> [JSON] {
        guard let table = commandTable else { return [] }
        return (try? core.palette(table: table, text: text, tested: applying)) ?? []
    }

    /// A command chosen in the palette: the palette closes and the command is run with
    /// nothing given, as its menu item or its key would run it — what it lacks is asked
    /// for as any command's is.
    public func runFromPalette(_ name: String) async {
        paletteOpen = false
        await run([.string(name)])
    }

    /// The palette's text accepted: the row selected is run — the one the arrow keys
    /// left it on (`selected`, an index into what the text finds), else the first of
    /// what was typed; with nothing typed and none selected, or nothing found, nothing is.
    public func acceptPalette(_ text: String, selected: Int? = nil) async {
        let entries = paletteEntries(text)
        let index = selected ?? (text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : 0)
        guard let index, entries.indices.contains(index), let name = entries[index]["command"]?.string
        else { return }
        await runFromPalette(name)
    }

    /// The row of the palette's list selected after an arrow key (`by`: +1 down, -1 up)
    /// from the one selected now, among what `text` finds: the command loop's step
    /// (`Core.paletteStep`).
    public func paletteStep(_ text: String, selected: Int?, by: Int) -> Int? {
        (try? core.paletteStep(count: paletteEntries(text).count, selected: selected, by: by)) ?? nil
    }

    /// Of what a field that completes offers (`options`: [{"value" "text"}]), those that
    /// fit what was typed — the first of them, and how many fit: what a searchable
    /// picker lists (the core's `completions`: found as the store finds them).
    public func completions(of options: JSON, for text: String) -> (options: [JSON], total: Int) {
        (try? core.completions(options: options, text: text)) ?? ([], 0)
    }

    /// What a field that completes among more than a field is sent (`gadget`: it says
    /// `"complete"` — the query its options are the result of, and the query's inputs)
    /// offers for what was typed, asked of the server as the browser's field asks it:
    /// the graph function `options` (`GET /api/graph?fn=options`), which finds those
    /// that fit among all the source holds now, the first of them and how many there
    /// are. Where the server is not to be asked — what is shown was drawn from the copy,
    /// the transport has no server, the token may not read the whole graph, the gadget
    /// names no query — or does not answer, those the pane came with are searched by the
    /// core (`completions(of:for:)`), as offline.
    public func completions(asking gadget: JSON, for text: String) async -> (options: [JSON], total: Int) {
        if !offline, let complete = gadget["complete"], let query = complete["q"]?.string {
            let args: JSON = [.string(query), complete["in"] ?? [], ["text": .string(text)]]
            let asked = [URLQueryItem(name: "fn", value: "options"), URLQueryItem(name: "args", value: args.serialized)]
            if let out = try? await transport.read("/api/graph", asked)["result"], let options = out["options"]?.array {
                return (options, Int(out["total"]?.number ?? Double(options.count)))
            }
        }
        return completions(of: gadget["options"] ?? [], for: text)
    }

    /// Whether the object wanted can be named in a sheet instead of pointed at.
    public var canNameWanted: Bool { wanted?.naming != nil && asking == nil }

    /// The object wanted is named instead of pointed at — one not on the screen, or
    /// where pointing is not to hand: the sheet the command loop said to ask (one
    /// field: the view that accepts the argument's type, else one that completes among
    /// its objects). Accepted, what it holds answers the argument; cancelled, or left
    /// empty, the object is still to be pointed at.
    public func nameWanted() async {
        guard let wanted, let naming = wanted.naming, asking == nil else { return }
        await ask(naming, command: wanted.command, given: wanted.given, fromAddress: wanted.fromAddress, naming: true)
    }

    /// The command loop asks for a command's arguments in one sheet: the view that
    /// :accepts it (from the server; else drawn here over the copy of the graph), or a
    /// field for each argument, each holding what the command has for it.
    func ask(_ asking: JSON, command: JSON, given: [String: JSON], fromAddress: Bool, naming: Bool = false) async {
        let name = asking["command"]?.string ?? command[0]?.string ?? ""
        let doc = asking["doc"]?.string ?? name
        let fields = (asking["args"]?.array ?? []).map {
            Asking.Field(arg: $0["arg"]?.string ?? "", type: $0["type"]?.string ?? "any", value: $0["value"]?.string)
        }
        let supplied = JSON.object(
            Dictionary(
                fields.compactMap { f in
                    f.value.map { (f.arg, f.type == "any" ? JSON.value($0) : JSON.string($0)) }
                },
                uniquingKeysWith: { a, _ in a }))
        var view: JSON?
        // (the server is told the document the command is run in: an argument whose
        // type only that document declares is asked for as its supertypes there are)
        var asked = asking
        if let shown = self.name, case .object(var o) = asking {
            o["ui"] = .string(shown)
            asked = .object(o)
        }
        do {
            view = try await transport.acceptPanes(command: name, supplied: supplied, asking: asked)
        } catch {
            // (the core is given the document itself — the one shown, as it was drawn or
            // as the copy keeps it — and reads its types from it, as the server does)
            if await readied() {
                let source = tree?.source ?? self.name.flatMap { cache?.source($0) }
                view = try? await room.ask { [asked] in
                    try $0.acceptPanes(command: name, supplied: supplied, asking: asked, source: source)
                }
            }
        }
        let prepared = (try? core.prepareSheet(asking: asking, view: view, remembered: Remembered.all)) ?? [:]
        let reads = (prepared["reads"]?.object ?? [:]).compactMapValues(\.string)
        release()
        for (name, value) in prepared["live"]?.object ?? [:] { value.string.map { setLive(name, $0) } }
        // the gadgets that decide how another value is asked for, and what they hold now
        var decided: [String: String] = [:]
        func deciding(_ pane: JSON) {
            if let gadget = pane["gadget"], gadget["decides"]?.bool == true, let live = gadget["live"]?.string {
                decided[live] = held(live) ?? ""
            }
            pane.children.forEach(deciding)
        }
        view?["root"].map(deciding)
        self.asking = Asking(
            command: command, given: given, doc: doc, title: prepared["title"]?.string ?? doc, fields: fields,
            tree: view.map(PaneTree.init), reads: reads,
            remembers: (prepared["remember"]?.object ?? [:]).compactMapValues(\.string), fromAddress: fromAddress,
            naming: naming, asked: asking, decided: decided)
        notice = nil
    }

    /// Whether a field of the sheet that decides how another of its values is asked
    /// for holds something other than what the sheet was made with.
    public var sheetIsStale: Bool {
        guard let asking else { return false }
        return asking.decided.contains { (held($0.key) ?? "") != $0.value }
    }

    /// The sheet is made again from what its fields now hold (the browser's
    /// `sheet-follow`): each argument as the sheet has it, an empty one lacking. A value
    /// whose kind another argument decides — the attribute it is of — is then asked for
    /// as that attribute's values are. What was typed stays: the fields begin on it.
    public func followSheet() async {
        guard let asking, case .object(var asked) = asking.asked else { return }
        asked["args"] = .array(
            (asked["args"]?.array ?? []).map { field in
                guard case .object(var f) = field, let arg = f["arg"]?.string else { return field }
                let now = held(asking.reads[arg] ?? arg) ?? ""
                f["value"] = now.isEmpty ? nil : .string(now)
                return .object(f)
            })
        await ask(
            .object(asked), command: asking.command, given: asking.given, fromAddress: asking.fromAddress,
            naming: asking.naming)
    }

    /// The pane that edits a value in place (an `:edit`) whose view holds the value
    /// under the live name `name`: the one, in what is shown or in the frame, that says
    /// it as what it "edits".
    public func editing(live name: String) -> JSON? {
        func walk(_ pane: JSON) -> JSON? {
            if pane["edits"]?.string == name, pane["changed"] != nil { return pane }
            return pane.children.lazy.compactMap(walk).first
        }
        return tree?.root.flatMap(walk) ?? frameTree?.root.flatMap(walk)
    }

    /// Whether a value edited in place under the live name `name` is held changed and
    /// not yet given: what its gadget holds is not what the pane was drawn with.
    public func uncommitted(live name: String) -> Bool {
        guard let held = held(name), let pane = editing(live: name) else { return false }
        return held != (pane["value"]?.string ?? "")
    }

    /// A value edited in place is given: where the live name `name` is one an `:edit`
    /// pane says, and what is held under it is not what the pane was drawn with, the
    /// pane's command runs through the one loop with the held value last, a plain
    /// value — as the browser issues it when the element holding it changes. What was
    /// held is then let go: the gadget shows what the tree, drawn again, gives it.
    public func commit(live name: String) async {
        guard let pane = editing(live: name), let base = pane["changed"]?.array, let held = held(name) else { return }
        if held != (pane["value"]?.string ?? "") { await run(.array(base + [.value(held)])) }
        release { $0 == name }
    }

    /// The sheet is accepted: what it holds is the command's arguments, and it runs
    /// (an object left empty is then pointed at).
    public func acceptSheet() async {
        guard let asking, let table = commandTable else { return }
        // a field that decides how another is asked for was changed: the sheet is made
        // again first, and stays (as the browser's does)
        if sheetIsStale {
            await followSheet()
        } else {
            await accept(asking, table: table)
        }
    }

    /// What the sheet holds is given to its command, and the sheet goes.
    private func accept(_ asking: Asking, table: JSON) async {
        var values: [String: String] = [:]
        for f in asking.fields {
            if let v = held(asking.reads[f.arg] ?? f.arg) { values[f.arg] = v }
        }
        for (held, name) in asking.remembers {
            if let v = self.held(held) { Remembered.keep(name, v) }
        }
        self.asking = nil
        release()
        if asking.naming {
            // the object wanted, named: it answers the argument as one pointed at does
            guard let wanted, let naming = wanted.naming else { return }
            do {
                if let object = try core.named(naming: naming, values: values) { await give(object, given: wanted.given) }
            } catch {
                notice = plainly(error)
            }
            return
        }
        do {
            let again = try core.accepted(table: table, command: asking.command, values: values)
            await run(
                again, given: asking.given.merging(["moldable/accepted": true]) { _, new in new }, table: table,
                fromAddress: asking.fromAddress)
        } catch {
            notice = plainly(error)
        }
    }

    /// The sheet is cancelled: the command is not run.
    public func cancelSheet() {
        asking = nil
        release()
    }

    /// The command's question is answered yes: it runs.
    public func confirm() async {
        guard let confirming, let table = commandTable else { return }
        self.confirming = nil
        await run(
            confirming.command, given: confirming.given.merging(["moldable/confirmed": true]) { _, new in new },
            table: table, fromAddress: confirming.fromAddress)
    }

    /// The command's question is answered no: nothing is done.
    public func cancelConfirming() { confirming = nil }

    /// The argument wanted is not given: the command is not run.
    public func cancelWanted() {
        wanted = nil
        answers = [:]
    }

    private func give(_ value: JSON, given: [String: JSON]) async {
        guard let wanted, let table = commandTable else { return }
        let next = (try? core.give(command: wanted.command, index: wanted.index, value: value)) ?? wanted.command
        self.wanted = nil
        answers = [:]
        await run(next, given: given, table: table, fromAddress: wanted.fromAddress)
    }
}

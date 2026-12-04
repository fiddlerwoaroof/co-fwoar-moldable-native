import Foundation
import Observation

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// One window's moldable UI: which UI is shown, the state it is in, its pane tree,
/// and the one command loop every gesture and gadget goes through. A port's views
/// observe it and call `gesture` and `run`; nothing else changes the state.
///
/// The loop is the core's (co.fwoar.moldable-native.loop): it says what a gesture
/// runs and what a command does to the state; the session applies the state, asks
/// the transport for the tree again when the state changed, and does the effects
/// left for the host — showing another UI here; the rest are said, not done yet.
///
/// Given an `OfflineCache`, it reads without the server: `sync()` copies the graph,
/// the components, the listing and every UI's source; each UI drawn online keeps its
/// source too. When the server cannot be reached, the core draws the tree from the
/// copy (`offline` says so). Either way the document's tested translators are
/// answered by the core over the copy of the graph, for the objects shown.
@MainActor
@Observable
public final class Session {
    public let transport: Transport
    private let core: Core
    public let cache: OfflineCache?
    /// Whether the tree shown was drawn from the copy, the server not answering.
    public private(set) var offline = false
    /// Whether the core holds a copy of the graph (synced, or kept from before).
    public private(set) var hasGraph = false

    public private(set) var uis: [UIEntry] = []
    public private(set) var name: String?
    public private(set) var tree: PaneTree?
    public private(set) var state: JSON = [:]
    /// What the session could not do, said to the person (an effect this port does
    /// not do yet, an argument it cannot ask for yet, a server's refusal).
    public private(set) var notice: String?
    /// Whether a tree is being fetched.
    public private(set) var loading = false
    /// The translators that ask the graph, answered for the objects shown ({id
    /// {object answer}}): by the core over the copy of the graph. With no copy they
    /// do not apply.
    public private(set) var tested: JSON = [:]
    /// The application's frame (its shell document's EDN text), whose route table
    /// says what an address shows; set by the app. With none, an address inside the
    /// application is not followed.
    public var frame: String?
    /// The frame's own pane tree, where the application draws its pages inside it
    /// (`PaneTree.placing`): the wiki's shell, its sidebar and its places.
    public var frameTree: PaneTree?
    /// The part of the page an address pointed at (its fragment), for the view to
    /// scroll to once it is drawn.
    public private(set) var fragment: String?
    /// How many times something has been pointed at: a view scrolls when this changes,
    /// so pointing at the same place again scrolls again.
    public private(set) var pointings = 0
    /// The address shown (its path, and its fragment if it had one), as the browser's
    /// address bar would say it: what a link followed went to, or where the route table
    /// shows a command that ran (`co.fwoar.moldable-native.loop/executed`). Nil before
    /// anything is shown, or when what is shown has no address.
    public private(set) var address: String?
    /// The addresses shown before this one, the most recent last; and those gone back
    /// from, to go forward to again.
    public private(set) var backList: [String] = []
    public private(set) var forwardList: [String] = []
    /// The name of the application's frame document, for `loadFrame` to try again.
    private var frameName: String?
    /// Which redraw is the latest: an answer to an earlier one is dropped.
    private var generation = 0
    /// An argument the command loop wants and was not given: an object is pointed at
    /// (`accepting` names its type, and a gesture answers it), a value asked for in a
    /// sheet (`asking`). Nil at the top level, where gestures run commands.
    public private(set) var wanted: Wanted?
    /// The port's words for its gestures, for the menu and the pointer's line ({gesture
    /// words}): a gesture it has no way of making is left out, its commands reached by
    /// the menu.
    public var gestureWords: JSON = Session.platformWords
    /// The core's answers for the presentations shown (what a gesture runs, the menu, the
    /// pointer's line), kept until the tree, the input context or the words change:
    /// drawing asks them of every presentation, every time.
    @ObservationIgnored private var answers: [String: JSON] = [:]
    /// Effects of the application's own, done by the app: name -> (argument) ->
    /// whether it drew a tree. Consulted before the session's own.
    public typealias Effect = @MainActor (Session, JSON?) async -> Bool
    private var effects: [String: Effect] = [:]

    /// Point at a part of what is drawn (a heading's id, a note): the view scrolls to it.
    public func point(at fragment: String) {
        self.fragment = fragment
        pointings += 1
    }

    /// Do an effect of the application's own (`show-page`, say) when a command leaves it.
    public func handle(_ effect: String, _ perform: @escaping Effect) { effects[effect] = perform }

    /// Say something under the UI (what the application could not do here).
    public func say(_ text: String) { notice = text }

    /// Show a tree the application made itself (what it draws with no document:
    /// the wiki's gallery of its UIs), in place of the UI shown.
    public func present(_ made: PaneTree) {
        generation += 1
        answers = [:]
        tree = made
        fragment = nil
    }

    public init(transport: Transport, core: Core, cache: OfflineCache? = nil) {
        self.transport = transport
        self.core = core
        self.cache = cache
        if let cache { hasGraph = loadCopy(cache) }
    }

    /// Give the core the copy kept: the graph and the components -> whether there was one.
    private func loadCopy(_ cache: OfflineCache) -> Bool {
        guard let snapshot = cache.snapshot else { return false }
        do {
            try core.load(snapshot: snapshot)
            try core.setLibrary(cache.library ?? [:])
            return true
        } catch {
            notice = "the copy kept could not be read: \(error)"
            return false
        }
    }

    public func refreshListing() async {
        do {
            uis = try await transport.listing()
            try? cache?.saveListing(uis)
        } catch {
            if let kept = cache?.listing {
                uis = kept
                offline = true
                notice = offlineNotice
            } else {
                notice = "could not list the UIs: \(error)"
            }
        }
    }

    private var offlineNotice: String {
        let when = cache?.syncedAt.map { " of \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        return "offline: drawn from the copy\(when)"
    }

    /// Copy what it takes to read without the server: the graph, the components,
    /// the listing, and every UI's source. -> how many UIs were kept.
    @discardableResult
    public func sync() async -> Int {
        guard let cache else { return 0 }
        do {
            let snapshot = try await transport.snapshot()
            let library = try await transport.library()
            let listing = try await transport.listing()
            try cache.saveSnapshot(snapshot)
            try cache.saveLibrary(library)
            try cache.saveListing(listing)
            uis = listing
            var kept = 0
            for ui in listing {
                if let source = try? await transport.panes(name: ui.name, state: [:]).source {
                    try cache.saveSource(ui.name, source)
                    kept += 1
                }
            }
            hasGraph = loadCopy(cache)
            notice = "copied \(kept) UIs to read offline"
            return kept
        } catch {
            notice = "could not copy for offline: \(error)"
            return 0
        }
    }

    /// Show a UI, in its initial state (or `state` over it).
    public func show(_ name: String, state: JSON = [:]) async {
        self.name = name
        self.state = state
        notice = nil
        fragment = nil
        await redraw()
    }

    /// Ask for the tree again, in the state the session holds. Only the latest redraw's
    /// answer is shown: one that comes after a later redraw began is dropped.
    public func redraw() async {
        guard let name else { return }
        generation += 1
        let mine = generation
        let state = self.state
        loading = true
        defer { if mine == generation { loading = false } }
        do {
            let tree = try await transport.panes(name: name, state: state)
            guard mine == generation else { return }
            if let source = tree.source { try? cache?.saveSource(name, source) }
            offline = false
            shown(tree)
        } catch {
            guard mine == generation else { return }
            if hasGraph, let source = cache?.source(name) {
                do {
                    var tree = try core.panes(source: source, state: state)
                    tree.source = source
                    offline = true
                    shown(tree)
                    notice = offlineNotice
                } catch {
                    notice = "could not draw \(name) from the copy: \(error)"
                }
            } else {
                notice = "could not draw \(name): \(error)"
            }
        }
    }

    /// A tree to show: its state taken, and its tested translators answered for the
    /// objects in it (by the core, over the copy of the graph, where there is one).
    private func shown(_ tree: PaneTree) {
        self.tree = tree
        state = tree.state
        tested = [:]
        answers = [:]
        let asks = (tree.table["translators"]?.array ?? []).contains { $0["tested"]?.bool == true }
        if asks, hasGraph, let source = tree.source {
            let objects = tree.objects
            if !objects.isEmpty, let answer = try? core.applicable(source: source, objects: objects) { tested = answer }
        }
    }

    /// Run a command `[name arg ...]`; an argument naming a key of `given` is what
    /// it holds (a translator's "object": the presentation it fired on). A command the
    /// route table has a row for is shown at its address, as the browser's address
    /// follows it (unless it was run for an address).
    public func run(_ command: JSON, given: [String: JSON] = [:]) async {
        guard let table = tree?.table ?? frameTree?.table else { return }
        await run(command, given: given, table: table, fromAddress: false)
    }

    private func run(_ command: JSON, given: [String: JSON] = [:], table: JSON, fromAddress: Bool) async {
        do {
            let out = try core.run(table: table, command: command, given: .object(given), state: state)
            if let wanting = out["wanting"] {
                want(wanting, command: command, given: given, fromAddress: fromAddress)
                return
            }
            if let unknown = out["unknown"]?.string {
                notice = "no command \(unknown)"
                return
            }
            if let next = out["state"] { state = next }
            notice = nil
            var shown = false
            for effect in out["effects"]?.array ?? [] {
                shown = await perform(effect) || shown
            }
            if out["changed"]?.bool == true && !shown { await redraw() }
            if !fromAddress, let frame,
                let at = try? core.executed(table: table, frame: frame, command: command, given: .object(given)),
                let path = at["path"]?.string, path != address
            {
                if at["history"]?.string != "replace", let address {
                    backList.append(address)
                    forwardList = []
                }
                address = path
            }
        } catch {
            notice = "\(error)"
        }
    }

    /// An effect the core left for the host -> whether it drew a tree.
    private func perform(_ effect: JSON) async -> Bool {
        let parts = effect.array ?? []
        let what = parts.first?.string ?? ""
        let arg: JSON? = parts.count > 1 ? parts[1] : nil
        if let perform = effects[what] { return await perform(self, arg) }
        switch what {
        case "show-ui":
            if let name = arg?.text, !name.isEmpty {
                await show(name.hasPrefix("=") ? String(name.dropFirst()) : name)
                return true
            }
        case "inspect":
            if let object = arg?["object"]?.string, uis.contains(where: { $0.name == "inspect" }) || uis.isEmpty {
                await show("inspect", state: ["path": .string(object)])
                return true
            }
        case "navigate":
            // its page: where a link that presents it goes (a section of it), else its
            // address by the route table
            if let object = arg?["object"]?.string, frame != nil {
                return await follow(arg?["href"]?.string ?? "/" + object)
            }
        case "scroll-to":
            if let target = arg?["object"]?.string ?? arg?.string {
                point(at: target.hasPrefix("=") ? String(target.dropFirst()) : target)
                return false
            }
        case "copy":
            if let text = arg?["object"]?.string ?? arg?.string {
                Self.copy(text.hasPrefix("=") && arg?["object"] == nil ? String(text.dropFirst()) : text)
                notice = "copied"
                return false
            }
        case "copy-link":
            // the address shown, at that place on the page
            if let id = arg?["object"]?.string ?? arg?.string {
                let page = (address ?? "").split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
                Self.copy(page + "#" + id)
                notice = "link copied"
                return false
            }
        case "open-url":
            if let address = arg?["object"]?.string ?? arg?.string, let url = URL(string: address), url.scheme != nil {
                Self.open(url)
                return false
            }
        default:
            break
        }
        notice = "not done here yet: \(what)\(arg.map { " " + ($0["title"]?.string ?? $0["object"]?.string ?? $0.text) } ?? "")"
        return false
    }
}

extension Session {
    /// Text on the platform's clipboard.
    static func copy(_ text: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }

    /// An address outside the application, opened by the system (a browser, mail).
    static func open(_ url: URL) {
        #if canImport(AppKit)
        NSWorkspace.shared.open(url)
        #elseif canImport(UIKit)
        UIApplication.shared.open(url)
        #endif
    }
}

// MARK: - Gestures and the input context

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

    /// The value asked for in a sheet, or nil.
    public var asking: Wanted? { wanted.flatMap { $0.isValue ? $0 : nil } }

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
        guard let table = tree?.table else { return nil }
        return remembered("\(gesture)|\(presentation.serialized)") {
            try core.gesture(table: table, tested: tested, on: presentation, gesture, accepting: accepting)
        }
    }

    /// What a gesture on a presentation would run, in words.
    public func pointerDoc(_ gesture: String, on presentation: JSON) -> String? {
        hit(gesture, on: presentation)?["doc"]?.string
    }

    /// The line said while a presentation is pointed at (hovered, or held): its type and
    /// what each gesture would do, in this platform's words.
    public func pointerLine(on presentation: JSON) -> String? {
        guard let table = tree?.table else { return nil }
        return remembered("line|\(presentation.serialized)") {
            try core.pointerDoc(table: table, tested: tested, on: presentation, accepting: accepting, words: gestureWords)
                .map(JSON.string)
        }?.string
    }

    /// The menu a presentation raises (a right click, a long press, or a click where
    /// select does nothing): one entry per command a translator offers.
    public func menu(for presentation: JSON) -> [JSON] {
        guard let table = tree?.table else { return [] }
        return remembered("menu|\(presentation.serialized)") {
            .array(try core.menu(table: table, tested: tested, on: presentation, accepting: accepting, words: gestureWords))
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
    public func choose(_ item: JSON, on presentation: JSON) async {
        if accepting != nil {
            await answer(item["result"] ?? presentation)
        } else if let command = item["command"] {
            await run(command, given: ["object": presentation])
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
            doc: doc, prompt: prompt, fromAddress: fromAddress)
        answers = [:]
        notice = nil
    }

    /// The object pointed at answers the argument wanted: the command runs again with it.
    public func answer(_ object: JSON) async {
        guard let wanted, !wanted.isValue else { return }
        let key = "accepted:\(wanted.arg)"
        await give(.string(key), given: wanted.given.merging([key: object]) { _, new in new })
    }

    /// The value typed in the sheet answers the argument wanted (a plain value, marked
    /// as one).
    public func answer(value: String) async {
        guard let wanted, wanted.isValue else { return }
        await give(.string(value.hasPrefix("=") ? value : "=" + value), given: wanted.given)
    }

    /// The argument wanted is not given: the command is not run.
    public func cancelWanted() {
        wanted = nil
        answers = [:]
    }

    private func give(_ value: JSON, given: [String: JSON]) async {
        guard let wanted, let table = tree?.table ?? frameTree?.table else { return }
        var parts = wanted.command.array ?? []
        while parts.count <= wanted.index + 1 { parts.append(.null) }
        parts[wanted.index + 1] = value
        self.wanted = nil
        answers = [:]
        await run(.array(parts), given: given, table: table, fromAddress: wanted.fromAddress)
    }
}

// MARK: - Addresses: the frame, links, back and forward

extension Session {
    /// Load the application's frame document (`name`: the wiki's shell): its route
    /// table, and its own pane tree to draw pages in. Its source is kept to read
    /// offline; when the server does not answer, the frame is drawn from the copy.
    /// -> whether there is a frame. Following a link tries again while there is none.
    @discardableResult
    public func loadFrame(_ name: String) async -> Bool {
        frameName = name
        do {
            let made = try await transport.panes(name: name, state: [:])
            if let source = made.source { try? cache?.saveSource(name, source) }
            frame = made.source
            frameTree = made
            return true
        } catch {
            if hasGraph, let source = cache?.source(name), let made = try? core.panes(source: source) {
                var made = made
                made.source = source
                frame = source
                frameTree = made
                return true
            }
            notice = "could not load the frame (\(name)): \(error)"
            return false
        }
    }

    /// Follow a link in what is drawn: an address inside the application goes through
    /// its route table to the command it runs, through the one loop (as the browser's
    /// router does), and becomes the address shown, the one before it kept to go back
    /// to; a link to a place in what is shown (`#id`) is pointed at, nothing run.
    /// -> false for an address outside the application (the host opens it).
    @discardableResult
    public func follow(_ href: String) async -> Bool {
        if href.hasPrefix("#") {
            point(at: String(href.dropFirst()).removingPercentEncoding ?? String(href.dropFirst()))
            return true
        }
        guard let url = URL(string: href, relativeTo: URL(string: "app:/")) else { return false }
        if let scheme = URL(string: href)?.scheme, scheme != "app" { return false }
        let path = url.path.isEmpty ? "/" : url.path
        let shownAt = path + (url.fragment.map { "#" + $0 } ?? "")
        let previous = address
        guard await go(to: shownAt) else { return true }
        if let previous, previous != shownAt {
            backList.append(previous)
            forwardList = []
        }
        return true
    }

    /// Back to the address shown before this one -> whether there was one.
    @discardableResult
    public func goBack() async -> Bool {
        guard let previous = backList.popLast() else { return false }
        if let address { forwardList.append(address) }
        await go(to: previous)
        return true
    }

    /// Forward to the address gone back from -> whether there was one.
    @discardableResult
    public func goForward() async -> Bool {
        guard let next = forwardList.popLast() else { return false }
        if let address { backList.append(address) }
        await go(to: next)
        return true
    }

    /// Show what an address shows (a path, and a fragment to point at), by the route
    /// table: it becomes the address shown. -> whether something was run.
    @discardableResult
    private func go(to shownAt: String) async -> Bool {
        if frame == nil, let frameName { await loadFrame(frameName) }
        guard let url = URL(string: shownAt, relativeTo: URL(string: "app:/")) else { return false }
        let path = (url.path.isEmpty ? "/" : url.path)
        // before any UI is shown, the frame's own command table (its router's commands)
        guard let frame, let table = tree?.table ?? frameTree?.table else {
            notice = "no route table to follow \(shownAt) by"
            return false
        }
        do {
            guard let command = try core.address(table: table, frame: frame, path: path) else {
                notice = "nothing is at \(path)"
                return false
            }
            await run(command, table: table, fromAddress: true)
            address = shownAt
            if let fragment = url.fragment { point(at: fragment) }
            return true
        } catch {
            notice = "\(error)"
            return false
        }
    }
}

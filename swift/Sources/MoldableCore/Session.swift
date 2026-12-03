import Foundation
import Observation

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
    /// Effects of the application's own, done by the app: name -> (argument) ->
    /// whether it drew a tree. Consulted before the session's own.
    public typealias Effect = @MainActor (Session, JSON?) async -> Bool
    private var effects: [String: Effect] = [:]

    /// Point at a part of what is drawn (a heading's id, a note): the view scrolls to it.
    public func point(at fragment: String) { self.fragment = fragment }

    /// Do an effect of the application's own (`show-page`, say) when a command leaves it.
    public func handle(_ effect: String, _ perform: @escaping Effect) { effects[effect] = perform }

    /// Follow a link in what is drawn: an address inside the application goes through
    /// its route table to the command it runs, through the one loop (as the browser's
    /// router does) -> false for an address outside it (the host opens it).
    @discardableResult
    /// Say something under the UI (what the application could not do here).
    public func say(_ text: String) { notice = text }

    /// Show a tree the application made itself (what it draws with no document:
    /// the wiki's gallery of its UIs), in place of the UI shown.
    public func present(_ made: PaneTree) {
        tree = made
        fragment = nil
    }

    public func follow(_ href: String) async -> Bool {
        guard let url = URL(string: href, relativeTo: URL(string: "app:/")) else { return false }
        if let scheme = URL(string: href)?.scheme, scheme != "app" { return false }
        let path = url.path.isEmpty ? "/" : url.path
        guard let frame, let table = tree?.table else {
            notice = "no route table to follow \(href) by"
            return true
        }
        do {
            guard let command = try core.address(table: table, frame: frame, path: path) else {
                notice = "nothing is at \(path)"
                return true
            }
            await run(command)
            fragment = url.fragment
        } catch {
            notice = "\(error)"
        }
        return true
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

    /// Ask for the tree again, in the state the session holds.
    public func redraw() async {
        guard let name else { return }
        loading = true
        defer { loading = false }
        do {
            let tree = try await transport.panes(name: name, state: state)
            if let source = tree.source { try? cache?.saveSource(name, source) }
            offline = false
            shown(tree)
        } catch {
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
        let asks = (tree.table["translators"]?.array ?? []).contains { $0["tested"]?.bool == true }
        if asks, hasGraph, let source = tree.source {
            let objects = tree.objects
            if !objects.isEmpty, let answer = try? core.applicable(source: source, objects: objects) { tested = answer }
        }
    }

    /// What a gesture on a presentation would run, in words (the pointer's line).
    public func pointerDoc(_ gesture: String, on presentation: JSON) -> String? {
        guard let table = tree?.table else { return nil }
        return (try? core.gesture(table: table, tested: tested, on: presentation, gesture))??["doc"]?.string
    }

    /// The menu a presentation raises (a right click, a long press).
    public func menu(for presentation: JSON) -> [JSON] {
        guard let table = tree?.table else { return [] }
        return (try? core.menu(table: table, tested: tested, on: presentation)) ?? []
    }

    /// A gesture on a presentation: run what the best translator for it offers.
    public func gesture(_ gesture: String, on presentation: JSON, given extra: [String: JSON] = [:]) async {
        guard let table = tree?.table else { return }
        do {
            guard let hit = try core.gesture(table: table, tested: tested, on: presentation, gesture),
                let command = hit["command"]
            else { return }
            await run(command, given: extra.merging(["object": presentation]) { a, _ in a })
        } catch {
            notice = "\(error)"
        }
    }

    /// Run a command `[name arg ...]`; an argument naming a key of `given` is what
    /// it holds (a translator's "object": the presentation it fired on).
    public func run(_ command: JSON, given: [String: JSON] = [:]) async {
        guard let table = tree?.table else { return }
        do {
            let out = try core.run(table: table, command: command, given: .object(given), state: state)
            if let wanting = out["wanting"] {
                // a sheet, or pointing, asks for it: to come in this port
                notice =
                    "\(wanting["doc"]?.string ?? "this") needs \(wanting["arg"]?.string ?? "an argument") "
                    + "(\(wanting["type"]?.string ?? "")): not asked for here yet"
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
        default:
            break
        }
        notice = "not done here yet: \(what)\(arg.map { " " + ($0["title"]?.string ?? $0["object"]?.string ?? $0.text) } ?? "")"
        return false
    }
}

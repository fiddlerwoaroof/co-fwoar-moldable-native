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
/// copy (`offline` says so). The document's tested translators are answered for the
/// objects shown by the server, over the graph as it is now (`/api/ui-applicable`) —
/// by the core over the copy only when the server cannot be asked.
@MainActor
@Observable
public final class Session {
    public let transport: Transport
    let core: Core
    /// The core on its own thread: where the graph is loaded and trees are drawn.
    let room: CoreRoom
    public let cache: OfflineCache?
    /// Whether the core holds a copy of the graph (synced, or kept from before) — or is
    /// taking one up, which whoever asks it to draw over the copy waits for (`readied`).
    public private(set) var hasGraph = false
    @ObservationIgnored private var takingUp: Task<Void, Never>?
    /// Told each tree the server sends (a UI's name, its tree): where an application
    /// keeps what came with it (`PaneTree.extras`), to draw it again offline.
    @ObservationIgnored public var received: ((String, PaneTree) -> Void)?
    /// Fetching ahead what the shown tree reaches (`Ahead`): the application gives it
    /// the candidates; with none, nothing is fetched ahead.
    @ObservationIgnored public let ahead = Ahead()

    public internal(set) var uis: [UIEntry] = []
    public internal(set) var displayed: DisplayedScreen = .empty(DisplayedScreen.Empty()) {
        didSet {
            if oldValue.tree != displayed.tree {
                inheritTable()
            } else if oldValue.holds != displayed.holds {
                // the server said again which commands apply: what is drawn disabled follows
                enablement()
            }
        }
    }

    /// What can be done where the session is: the shown view's command table over its
    /// frame's (CLIM's inheritance, `co.fwoar.moldable-native.loop/inherit`) — a view
    /// the application makes itself, with no table, still has the frame's (its router's
    /// commands, by which every address is followed). Nil before anything is shown.
    public private(set) var commandTable: JSON?
    /// The commands of the table that may not be run now, by name: one that needs an
    /// operation this session's capability lacks (the table's "ops"), or whose `:when`
    /// does not hold in the state shown (`tested`'s "commands"). It is the core's to
    /// say (`co.fwoar.moldable-native.loop/disabled`); a port draws what names one —
    /// a gadget, a menu's entry, a toolbar's item — disabled, or not at all.
    public private(set) var disabledCommands: Set<String> = []
    /// What the session could not do, said to the person (an effect this port does
    /// not do yet, an argument it cannot ask for yet, a server's refusal).
    public internal(set) var notice: String? { didSet { retry = nil } }
    /// What trying again would do, where what the notice says is a drawing that failed
    /// (offered beside it as Retry); nil for any other notice.
    public internal(set) var retry: (@MainActor @Sendable () async -> Void)?
    /// Whether a tree is being fetched.
    public internal(set) var loading = false
    /// Whether the tree being fetched is another screen's (`show`), not the one shown
    /// drawn again (`redraw`): what is shown meanwhile is the screen being left.
    public internal(set) var arriving = false
    /// The application's frame (its shell document's EDN text), whose route table
    /// says what an address shows; set by the app. With none, an address inside the
    /// application is not followed.
    public var frame: String?
    /// The frame's own pane tree, where the application draws its pages inside it
    /// (`PaneTree.placing`): the wiki's shell, its sidebar and its places.
    public var frameTree: PaneTree? { didSet { inheritTable() } }
    /// How many times something has been pointed at: a view scrolls when this changes,
    /// so pointing at the same place again scrolls again.
    public internal(set) var pointings = 0
    /// The address shown (its path, and its fragment if it had one), as the browser's
    /// address bar would say it: what a link followed went to, or where the route table
    /// shows a command that ran (`co.fwoar.moldable-native.loop/executed`). Nil before
    /// anything is shown, or when what is shown has no address.
    public internal(set) var address: String?
    /// Opens an address in a new window (the application's: SwiftUI's `openWindow`):
    /// what `open-window` does. Nil where there is only one window (a phone), and the
    /// address is then followed here.
    @ObservationIgnored public var openWindow: (@MainActor @Sendable (String) -> Void)?
    /// The addresses shown before this one, the most recent last; and those gone back
    /// from, to go forward to again.
    public internal(set) var backList: [String] = []
    public internal(set) var forwardList: [String] = []
    /// The name of the application's frame document, for `loadFrame` to try again.
    var frameName: String?
    /// Which redraw is the latest: an answer to an earlier one is dropped.
    var generation = 0
    /// Counts what changes the address (an address followed, a command with a route): one
    /// overtaken by a later one, as a slow page is by the next tapped, does not write
    /// its address when it ends — the address stays what is shown. It changes as a
    /// navigation begins, and at nothing else (not a redraw, not a retry): a view that
    /// must show what the reader went to — a phone's split view, its page column —
    /// follows this, and nothing else.
    public internal(set) var navigation = 0
    /// The address being followed (`go`): which navigation it is, the query it carries,
    /// and where it really is if its effect said (`shown(at:)`). Its own, by its number:
    /// a navigation overtaken by another neither reads nor clears the later one's.
    @ObservationIgnored var visit: Visit?
    /// An object the command loop wants and was not given: it is pointed at
    /// (`accepting` names its type, and a gesture answers it). Nil at the top level,
    /// where gestures run commands.
    public internal(set) var wanted: Wanted?
    /// The sheet asking for a command's arguments, all at once: the view that :accepts
    /// the command, or a field for each. Nil when nothing is asked.
    public internal(set) var asking: Asking?
    /// The live sources whose rows are said, each by the name it goes by: what the
    /// application says itself (`publish`) and what a gadget holds (`setLive`: what was
    /// typed or chosen in it, one row of one value). What the port can work out — what is
    /// being shown, the heading being read — is not kept here: it is asked for when it is
    /// read (`rows(of:)`). Each is observed on its own (`Said`): what follows one source is
    /// not drawn again because another's rows changed (a key typed in a sheet's field).
    @ObservationIgnored var said: [String: Said] = [:]
    /// The files each `:files` gadget holds, read as they were chosen, by the live name its
    /// names are read under (`<as>/value`), in the order they were given: what an effect
    /// run by the button of the view that holds the gadget takes (`accepted`), and
    /// nothing else finds.
    public internal(set) var heldFiles: [String: [HeldFile]] = [:]
    /// The command a view accepts where it stands, while it is begun (`run(_:acceptedAt:)`):
    /// an effect reads it before it awaits anything, to take what that view holds — its
    /// files — and nothing another view holds, and to refuse it (`refuse(_:_:)`).
    public internal(set) var accepted: Accepted?
    var acceptances = 0
    var refusals: Set<Int> = []
    /// How the application answers for a component of its own that provides live data
    /// (`provide(live:)`), by the component's tag.
    @ObservationIgnored var liveProviders: [String: LiveProvider] = [:]
    /// The question a command asks before it runs (its :confirm), or nil.
    public internal(set) var confirming: Confirming?
    /// Whether the palette — every command by name — is open (`openPalette`): the port
    /// shows what `paletteEntries` lists, and runs what is chosen (`runFromPalette`).
    public internal(set) var paletteOpen = false
    /// The server being asked which tested translators apply to what is shown: `tested`
    /// is its answer once this ends (nothing shown waits on it).
    @ObservationIgnored public internal(set) var answering: Task<Void, Never>?
    /// An object described (the framework's `describe`: every fact about it), for the
    /// port to show over what is shown; nil when none is.
    public var described: DescribedObject?
    /// A view being molded where it is (the framework's `design`): the designer's
    /// address, for the port to show over what is shown; nil when none is. Set to nil
    /// through `molded()`, which draws what is shown again.
    public internal(set) var molding: MoldedView?
    /// Where an object is explored (the browser's host says the same: `:explore-href`),
    /// followed through the route table by `moldable/explore`.
    public var exploreAddress: @MainActor @Sendable (String) -> String = { ref in
        "/graph?ent=" + (ref.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ref)
    }
    /// The port's words for its gestures, for the menu and the pointer's line ({gesture
    /// words}): a gesture it has no way of making is left out, its commands reached by
    /// the menu.
    public var gestureWords: JSON = Session.platformWords
    /// The core's answers for the presentations shown (what a gesture runs, the menu, the
    /// pointer's line), kept until the tree, the input context or the words change:
    /// drawing asks them of every presentation, every time.
    @ObservationIgnored var answers: [String: JSON] = [:]
    /// Effects of the application's own, done by the app: name -> (argument) ->
    /// whether it drew a tree. Consulted before the session's own.
    public typealias Effect = @MainActor @Sendable (Session, BoundArg?) async -> Bool
    public typealias Effects = @MainActor @Sendable (Session, [BoundArg]) async -> Bool
    var effects: [String: Effects] = [:]

    /// Do an effect of the application's own (`show-page`, say) when a command leaves it.
    public func handle(_ effect: String, _ perform: @escaping Effect) { effects[effect] = { await perform($0, $1.first) } }

    /// Say something under the UI (what the application could not do here).
    public func say(_ text: String) { notice = text }

    public init(transport: Transport, core: Core, cache: OfflineCache? = nil) {
        self.transport = transport
        self.core = core
        self.room = CoreRoom(core)
        self.cache = cache
        if let cache, cache.syncedAt != nil {
            // the copy kept is taken up on the core's thread, before anything else is asked of
            // it: the window is drawn, and the server asked, meanwhile
            hasGraph = true
            core.first { $0.load(kept: cache) }
            takingUp = Task { [weak self, room] in
                let copied = try? await room.ask { core in
                    _ = try? core.presented()  // (any call: what was to be done first is)
                    return core.copied
                }
                self?.took(up: copied)
            }
        }
    }

    /// Whether there is a copy for the core to draw from, once it has been taken up.
    func readied() async -> Bool {
        await takingUp?.value
        return hasGraph
    }

    private func took(up copied: Result<Bool, Core.Failure>?) {
        switch copied {
        case .success(let had): hasGraph = had
        case .failure(let failure):
            hasGraph = false
            notice = "The offline copy couldn't be read. \(failure.description)"
        case nil: break
        }
    }

    /// Copy what it takes to read without the server: the graph, the components,
    /// the listing, and every UI's source. -> how many UIs were kept.
    @discardableResult
    public func sync() async -> Int {
        guard let cache else { return 0 }
        do {
            // asked for by the version kept: unchanged, it is not sent again
            let snapshot = try await transport.snapshot(holding: cache.snapshot == nil ? nil : cache.snapshotVersion)
            let library = try await transport.library()
            let listing = try await transport.listing()
            if let text = snapshot.text {
                try cache.saveSnapshot(text, version: snapshot.version)
            } else {
                cache.snapshotIsCurrent()
            }
            try cache.saveLibrary(library)
            try cache.saveListing(listing)
            uis = listing
            markOnline()
            var kept = 0
            if let sources = try? await transport.sources() {
                // every source in one answer
                for ui in listing {
                    if let source = sources[ui.name] {
                        try cache.saveSource(ui.name, source)
                        kept += 1
                    }
                }
            } else {
                for ui in listing {
                    if let source = try? await transport.panes(name: ui.name, state: [:]).source {
                        try cache.saveSource(ui.name, source)
                        kept += 1
                    }
                }
            }
            took(up: try? await room.ask { $0.load(kept: cache) })
            let said = "Copied \(kept) UIs to read offline."
            notice = said
            // said, then gone: a success is not left standing under the page
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                if self?.notice == said { self?.notice = nil }
            }
            return kept
        } catch {
            notice = "Couldn't copy for offline reading. \(plainly(error))"
            retry = { [weak self] in await self?.sync() }
            return 0
        }
    }

    /// Show a UI, in its initial state (or `state` over it). Keeps any displayed `.custom`
    /// screen and its model intact until the new tree arrives.
    public func show(_ name: String, state: JSON = [:]) async {
        notice = nil
        await fetchDocument(name: name, state: state, scroll: ScreenScrollState(), arriving: true) { [weak self] in
            await self?.show(name, state: state)
        }
    }

    /// Ask for the tree again, in the state the session holds. Only the latest redraw's
    /// answer is shown: one that comes after a later redraw began is dropped.
    public func redraw() async {
        guard case .document(let current) = displayed else { return }
        await fetchDocument(name: current.name, state: current.state, scroll: current.scroll) { [weak self] in
            await self?.redraw()
        }
    }

    /// Run a command `[name arg ...]`; an argument naming a key of `given` is what
    /// it holds (a translator's "object": the presentation it fired on). A command the
    /// route table has a row for is shown at its address, as the browser's address
    /// follows it (unless it was run for an address).
    public func run(_ command: JSON, given: [String: JSON] = [:]) async {
        guard let table = commandTable else { return }
        await run(command, given: given, table: table, fromAddress: false)
    }

    /// -> whether the command was done: run, its effects performed (not asked for in a
    /// sheet, not wanting an argument, not to be confirmed, not unavailable or unknown,
    /// and the core not failing).
    @discardableResult
    func run(_ command: JSON, given: [String: JSON] = [:], table: JSON, fromAddress: Bool) async -> Bool {
        // Only a command the frame's route table has a row for is routing — whatever the
        // rows are; no command is named here: it alone begins a navigation (on a phone,
        // what shows the page), and writes the address and the history when it ends — as
        // a visit of its own, so an effect may say where what it shows really is
        // (`shown(at:)`). A command with no row leaves the address, the history and the
        // navigation as they are.
        let route = fromAddress ? nil : routed(command, given: given, table: table)
        if route != nil {
            navigation += 1
            visit = Visit(id: navigation, query: [:])
        }
        let mine = navigation
        defer { if route != nil, visit?.id == mine { visit = nil } }
        do {
            let out = try core.run(
                table: table, command: command, given: .object(given), state: state, tested: applying)
            if await pending(out, command: command, given: given, fromAddress: fromAddress) { return false }
            if let next = out["state"], case .document(var d) = displayed {
                d.state = next
                displayed = .document(d)
            }
            notice = nil
            var shown = false
            for effect in out["effects"]?.array ?? [] {
                shown = await perform(effect) || shown
            }
            if out["changed"]?.bool == true && !shown {
                await redraw()
                syncStateQueryIfShown(route: route, table: table)
            }
            if let route, mine == navigation {
                addressed(visit?.id == mine ? visit?.replaced ?? route.path : route.path, history: route.history)
            }
            return true
        } catch {
            notice = plainly(error)
            return false
        }
    }

    /// An effect the core left for the host -> whether it drew a tree.
    private func perform(_ effect: JSON) async -> Bool {
        let parts = effect.array ?? []
        let what = parts.first?.string ?? ""
        let args = parts.dropFirst().map { BoundArg(json: $0) ?? .value("") }
        let arg = args.first
        if let perform = effects[what] { return await perform(self, args) }
        switch what {
        case "show-ui":
            if let name = arg?.text, !name.isEmpty {
                // in the state the core gives it with it, where it gives one (an
                // application's effect said as showing a view: `effects!`), over the
                // address's query
                let given = parts.count > 2 ? parts[2].object ?? [:] : [:]
                await show(name, state: .object((queryState.object ?? [:]).merging(given) { $1 }))
                return true
            }
        case "inspect":
            if let object = arg?.objectRef, uis.contains(where: { $0.name == "inspect" }) || uis.isEmpty {
                // not routed: the inspector shown, the address and the history as they are
                await show("inspect", state: ["path": .string(object)])
                return true
            }
        case "navigate":
            // its page: where a link that presents it goes (a section of it), else its
            // address by the route table
            if let object = arg?.objectRef, frame != nil {
                return await follow(arg?.href ?? "/" + object)
            }
        case "open-window":
            // its page in a window of its own; with one window, here
            if let object = arg?.objectRef, frame != nil {
                let target = arg?.href ?? "/" + object
                guard let openWindow else { return await follow(target) }
                openWindow(target)
                return false
            }
        case "scroll-to":
            if let target = arg?.text {
                point(at: target)
                return false
            }
        case "copy":
            if let text = arg?.text {
                Self.copy(text)
                notice = "copied"
                return false
            }
        case "open-url":
            if let address = arg?.text, let url = URL(string: address), url.scheme != nil {
                Self.open(url)
                return false
            }
        case "change":
            // one attribute of an object, from the value it holds to another: its
            // values as the core gave them (nothing is not the empty text)
            return await change(Array(parts.dropFirst()))
        case "sort":
            // nothing for a session to do. A table whose document holds its order (a
            // `:sort` slot) is sorted by `set-slot`, its headings' command, and drawn
            // again; one that holds none is sorted by the port's own table, where it
            // is — this effect is the browser's way of asking its server for that.
            return false
        default:
            // the rest of the framework's own (Session+Effects)
            if let drew = await frameworkEffect(what, args) { return drew }
        }
        notice = "not done here yet: \(what)\(arg.map { " " + ($0.title ?? $0.text) } ?? "")"
        return false
    }

    private func syncStateQueryIfShown(route: (path: String, history: String?)?, table: JSON) {
        guard route == nil, case .document(let d) = displayed, let address else { return }
        let currentPath = String(address.prefix { $0 != "?" && $0 != "#" })
        let showsThisUI: Bool = {
            if currentPath == "/ui/\(d.name)" { return true }
            guard let frame,
                let resolved = try? core.address(table: table, frame: frame, path: currentPath),
                // (the address of no UI in particular shows the document that lists them)
                (try? core.document(shownBy: resolved)) == d.name
            else { return false }
            return true
        }()
        guard showsThisUI else { return }
        let q = stateQuery(d.state)
        let nextPath = currentPath + (q.isEmpty ? "" : "?\(q)")
        if nextPath != address { addressed(nextPath, history: nil) }
    }
}

// MARK: - The heading being read, and pointing

extension Session {
    /// Do an effect of the application's own that takes all its arguments (a reply: the
    /// object and what is said), each as the core bound it.
    public func handle(arguments effect: String, _ perform: @escaping Effects) { effects[effect] = perform }
}

// MARK: - Addresses: the frame, links, back and forward

extension Session {
    /// Load the application's frame document (`name`: the wiki's shell): its route
    /// table, and its own pane tree to draw pages in. Its source is kept to read
    /// offline; when the server does not answer, the frame is drawn from the copy.
    /// -> whether there is a frame. Following a link tries again while there is none.
    ///
    /// The frame's tree is kept with the copy as it is drawn, and a launch begins from
    /// the one kept: it is shown at once, without waiting on the server or on the core
    /// (which draws the frame in a time that grows with the number of pages), and the
    /// server's takes its place when it comes — in the background, so the first page
    /// is asked for meanwhile.
    @discardableResult
    public func loadFrame(_ name: String) async -> Bool {
        frameName = name
        if frameTree == nil, let kept = cache?.frame(name), kept.tree.source != nil {
            frame = kept.tree.source
            frameTree = kept.tree
            Task { await self.drawFrame(name, kept: kept) }
            return true
        }
        return await drawFrame(name, kept: nil)
    }

    /// The frame from the server, else — the server out of reach — from the copy: the
    /// tree `kept` where it was drawn over the graph the copy still holds, else the
    /// core's own drawing of it. What is drawn is kept for the next launch.
    private func drawFrame(_ name: String, kept: OfflineCache.KeptFrame?) async -> Bool {
        func show(_ made: PaneTree) {
            // (the same tree again changes nothing: nothing is drawn again for it)
            if frameTree != made {
                frame = made.source
                frameTree = made
            }
            if made != kept?.tree { try? cache?.saveFrame(name, made) }
        }
        do {
            let made = try await transport.panes(name: name, state: [:])
            if let source = made.source { try? cache?.saveSource(name, source) }
            received?(name, made)
            show(made)
            return true
        } catch {
            if let kept, kept.version != nil, kept.version == cache?.snapshotVersion { return true }
            if await readied(), let source = cache?.source(name), let made = try? await room.ask({ try $0.panes(source: source) }) {
                var made = made
                made.source = source
                show(made)
                return true
            }
            // (a tree kept over an older copy is better than none)
            if kept != nil { return true }
            notice = "Couldn't load the window's frame (\(name)). \(plainly(error))"
            return false
        }
    }

}

extension Session {
    /// The command table again, the view's over the frame's, when either changes.
    fileprivate func inheritTable() {
        defer { enablement() }
        answers[Session.toolbarAnswer] = nil
        guard tree != nil || frameTree != nil else {
            commandTable = nil
            return
        }
        do {
            commandTable = try core.inherit(parent: frameTree?.table, child: tree?.table)
        } catch {
            // never the view's table alone: an empty one would hide the frame's router
            notice = plainly(error)
            commandTable = frameTree?.table ?? tree?.table
        }
    }

    /// Which commands may not be run now, asked of the core again when the tree shown
    /// (its table, and the answers it came with) or the frame's changes.
    fileprivate func enablement() {
        let off = commandTable.flatMap { try? core.disabled(table: $0, tested: applying, state: state) } ?? []
        if off != disabledCommands { disabledCommands = off }
    }
}

extension Session {
    /// Whether the command called `name` may be run now (`disabledCommands`).
    public func enabled(_ name: String) -> Bool { !disabledCommands.contains(name) }

    /// Whether a command as it is written ([name, arg …]) may be run now: asked of the
    /// core with its arguments, so a `:when` about the object it is given is answered for
    /// that object; one the name alone holds back is not asked again.
    public func enabled(command: JSON) -> Bool {
        guard let name = command.array?.first?.string else { return true }
        guard enabled(name) else { return false }
        guard let table = commandTable else { return true }
        return (try? core.enabled(table: table, tested: applying, command: command, state: state)) ?? true
    }
}

extension Session {
    /// A command the route table has a row for: its address is the one shown, as the
    /// browser's address follows it (once in the history, unless it says to replace).
    /// What the core said a command still needs before it can run — a value asked for, an
    /// argument wanted, a confirmation — or that there is no such command: taken up
    /// -> whether it was (and the command is not run now).
    fileprivate func pending(_ out: JSON, command: JSON, given: [String: JSON], fromAddress: Bool) async -> Bool {
        if let asking = out["asking"] {
            await ask(asking, command: command, given: given, fromAddress: fromAddress)
            return true
        }
        if let wanting = out["wanting"] {
            want(wanting, command: command, given: given, fromAddress: fromAddress)
            return true
        }
        if let question = out["confirming"] {
            confirming = Confirming(
                question: question["question"]?.string ?? "", doc: question["doc"]?.string ?? "",
                values: (question["values"]?.array ?? []).map(\.text).filter { !$0.isEmpty },
                command: command, given: given, fromAddress: fromAddress)
            notice = nil
            return true
        }
        if let off = out["disabled"] {
            // not run, whatever named it: said, since a gadget for it should not have been there
            notice = "\(off["doc"]?.string ?? off["command"]?.string ?? "This"): not available here"
            return true
        }
        if let unknown = out["unknown"]?.string {
            notice = "no command \(unknown)"
            return true
        }
        return false
    }

    /// The address a command is shown at by the route table, and how it goes into the
    /// history -> nil where the table has no row for it.
    fileprivate func routed(_ command: JSON, given: [String: JSON], table: JSON) -> (path: String, history: String?)? {
        guard let frame,
            let at = try? core.executed(table: table, frame: frame, command: command, given: .object(given)),
            let path = at["path"]?.string
        else { return nil }
        return (path, at["history"]?.string)
    }

    /// A routed command's address written, as the browser's location is: a step in the
    /// history unless its row says to replace.
    func addressed(_ path: String, history: String?) {
        if applyHistory(
            from: historyState,
            op: ["op": "visit", "to": .string(path), "history": history.map(JSON.string) ?? .null]) == nil
        {
            address = path
        }
    }
}

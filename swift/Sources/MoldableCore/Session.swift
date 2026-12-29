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
    /// The core that answers what a hand does, on its own thread: gestures, commands, menus,
    /// addresses. It is told all it answers by and has no graph, so nothing a hand does waits
    /// for a drawing or for a copy being taken up.
    let room: CoreRoom
    /// The core that draws, on another: it has the graph of the copy kept, once something
    /// has asked for it (`readied`), and makes the views the server sends the data of.
    /// Another takes its place when a newer copy has been loaded into it (`renew`).
    @ObservationIgnored var graph: CoreRoom
    /// What is loaded in `graph`; nil until a copy is.
    @ObservationIgnored var loaded: Loaded?
    public let cache: OfflineCache?
    /// The writes made here and not yet answered: the one outbox of the copy's server.
    @ObservationIgnored let outbox: Outbox
    /// Whether a copy of the graph is kept (synced now, or before) to be drawn from: the
    /// core takes it up when it is first asked something of it.
    public internal(set) var hasGraph = false
    @ObservationIgnored var takingUp: Task<Void, Never>?
    /// The copy's graph being brought to the server's (`caughtUp`): one at a time.
    @ObservationIgnored var catchingUp: Task<CaughtUp, Error>?
    /// Told each tree the server sends (a UI's name, its tree): where an application
    /// keeps what came with it (`PaneTree.extras`), to draw it again offline.
    @ObservationIgnored public var received: (@Sendable (String, PaneTree) -> Void)?
    /// Fetching ahead what the shown tree reaches (`Ahead`): the application gives it
    /// the candidates; with none, nothing is fetched ahead.
    @ObservationIgnored public let ahead = Ahead()
    /// Whether a UI is drawn first by the core from the copy kept, the server asked
    /// meanwhile (facts#642deea1): what is shown is the device's drawing at once, and the
    /// server's tree, where it differs, is offered and not drawn over it (`Session+Drawing`,
    /// `changed`). Without a copy, or where the copy lacks what the drawing needs (`copyHolds`), the server's
    /// is waited for — `patience` at most, and then the copy's drawing is shown anyway.
    @ObservationIgnored public var drawsFirst = true
    /// Whether the copy holds all a UI in a state needs to be drawn as the server would
    /// draw it (the wiki's: the page's text): the application's. With none, it does.
    @ObservationIgnored public var copyHolds: (@MainActor @Sendable (String, JSON) async -> Bool)?
    /// How long a drawing the copy cannot make whole waits on the server before the
    /// copy's is shown anyway (nothing waits on the server longer: facts#6191e5bc).
    @ObservationIgnored public var patience: Duration = .milliseconds(800)
    /// The most a view an inspector left pending is waited for (`view`): then what went
    /// wrong is said, with a way to ask again — never a sign of waiting for ever. The
    /// server's answer, when it comes after, is kept for the next asking.
    @ObservationIgnored public var viewWait: Duration = .seconds(20)
    /// How long the session's stream of followed sources waits, after it failed, before it
    /// is opened again, the first time (`following`); each failure after doubles it, to
    /// `followRetryMost`.
    @ObservationIgnored public var followRetry: Duration = .seconds(1)
    @ObservationIgnored public var followRetryMost: Duration = .seconds(30)
    /// The session's one stream of the sources its panes follow, and what follows each
    /// (`Session+Follow`: facts#e0a96377).
    @ObservationIgnored let follows = FollowStream()
    /// The server being asked for the tree shown, drawn first from the copy or fetched
    /// ahead: its answer, where it differs, is offered (`changed`; nothing waits on it).
    @ObservationIgnored public internal(set) var reconciling: Task<Void, Never>?
    /// The server's tree for the UI shown, where it was the same drawing as the one shown
    /// from the copy: what a redraw names the panes held by (`held`).
    @ObservationIgnored var served: (name: String, tree: PaneTree)?
    /// When the copy was last asked for again because a drawing of it differed from the
    /// server's, and how often that may be (`copyDiffered`).
    @ObservationIgnored var copyRenewedAt: ContinuousClock.Instant?
    @ObservationIgnored public var copyRenewal: Duration = .seconds(600)

    public internal(set) var uis: [UIEntry] = []
    public internal(set) var displayed: DisplayedScreen = .empty(DisplayedScreen.Empty()) {
        didSet {
            // (what came underneath another screen is not this one's)
            if let changed, changed.name != name { self.changed = nil }
            settle()
        }
    }
    /// What is shown has changed underneath it (facts#8d71877c): a drawing of it came that
    /// nobody asked for — the server's after the device's own, or after a rebuild of its
    /// graph — and differs. What is drawn stays, and with it what is being typed or has been
    /// selected; a port says so discreetly, beside a gadget naming its command (`reload`,
    /// which shows it). Nil where nothing is waiting. What to do with such a drawing is
    /// the core's to say (`underneath`).
    public internal(set) var changed: Changed?
    /// The writes the session's own commands made, by what was shown (facts#fb0046ce): held
    /// until the rebuild that follows them has ended (`wroteShown`, `rebuildEnded`).
    @ObservationIgnored var written: JSON = []
    /// Told when a command of the session's own has written: where an application follows
    /// the rebuild it begins (the wiki's), to say when it has ended (`rebuildEnded`).
    @ObservationIgnored public var onWrite: (@MainActor @Sendable (Session) -> Void)?

    /// What can be done where the session is, as a view reads it while it is drawn: worked
    /// out by the core before what it is about is shown, and published with it (`once`).
    public let can = Can()
    /// What the application's core is to be asked of a tree before it is drawn (`said`).
    @ObservationIgnored public var foresight: Foresight?
    /// The panes drawn apart from the tree shown, the latest last (`ready`), and what was
    /// asked about while drawing that nothing foresaw (`wish`).
    @ObservationIgnored var beside: [JSON] = []
    @ObservationIgnored var wished = Interaction.Asked()
    @ObservationIgnored var wishing = false
    @ObservationIgnored var told = 0
    @ObservationIgnored let turns = Turns()
    /// The grids changed and not yet written (`setLive(_:columns:rows:)`).
    @ObservationIgnored var writing = 0
    /// What is being dragged, and what takes it (`dragBegan`).
    @ObservationIgnored var drag: Drag?
    @ObservationIgnored var dragging: Task<Void, Never>?
    @ObservationIgnored var settling: Task<Void, Never>?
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
    public var frame: String? { didSet { settle() } }
    /// The frame's own pane tree, where the application draws its pages inside it
    /// (`PaneTree.placing`): the wiki's shell, its sidebar and its places.
    public var frameTree: PaneTree? { didSet { settle() } }
    /// How many times something has been pointed at: a view scrolls when this changes,
    /// so pointing at the same place again scrolls again.
    public internal(set) var pointings = 0
    /// Where the main scroll was last asked to go (the `:scroll` effect: "top", "bottom",
    /// "page-up", "page-down"), and how many times one was asked: the main scroll moves
    /// when the count changes, so the same page down again pages again.
    public internal(set) var scrollAsked: String?
    public internal(set) var scrollings = 0
    /// The address shown (its path, and its fragment if it had one), as the browser's
    /// address bar would say it: what a link followed went to, or where the route table
    /// shows a command that ran (`co.fwoar.moldable-native.loop/executed`). Nil before
    /// anything is shown, or when what is shown has no address.
    public internal(set) var address: String? { didSet { settle() } }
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
    public internal(set) var wanted: Wanted? { didSet { settle() } }
    /// The sheet asking for a command's arguments, all at once: the view that :accepts
    /// the command, or a field for each. Nil when nothing is asked.
    public internal(set) var asking: Asking? { didSet { settle() } }
    /// The session it was made beside, where it was.
    @ObservationIgnored private var opener: ObjectIdentifier?
    /// The tool shown, if one is: its commands are in force over the rest.
    var mode: Mode? { didSet { settle() } }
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
    /// What was last found for the palette (`find`): every command as it opens.
    public internal(set) var paletteFound: [JSON] = []
    /// The server being asked which tested translators apply to what is shown: `tested`
    /// is its answer once this ends (nothing shown waits on it).
    @ObservationIgnored public internal(set) var answering: Task<Void, Never>?
    /// An object described (the framework's `describe`: every fact about it), for the
    /// port to show over what is shown; nil when none is.
    public var described: DescribedObject? { didSet { settle() } }
    /// A view being molded where it is (the framework's `design`): the designer's
    /// address, for the port to show over what is shown; nil when none is. Set to nil
    /// through `molded()`, which draws what is shown again.
    public internal(set) var molding: MoldedView?
    /// Where an object is explored (the browser's host says the same: `:explore-href`),
    /// followed through the route table by `moldable/explore`.
    public var exploreAddress: @MainActor @Sendable (String) -> String = { ref in
        // (`:` kept as it is, as every address the framework writes keeps it: facts#bd34bce8)
        var kept = CharacterSet.alphanumerics
        kept.insert(charactersIn: "-._~:")
        return "/graph?ent=" + (ref.addingPercentEncoding(withAllowedCharacters: kept) ?? ref)
    }
    /// The port's words for its gestures, for the menu and the pointer's line ({gesture
    /// words}): a gesture it has no way of making is left out, its commands reached by
    /// the menu.
    public var gestureWords: JSON = Session.platformWords { didSet { settle() } }
    /// Effects of the application's own, done by the app: name -> (argument) ->
    /// whether it drew a tree. Consulted before the session's own.
    public typealias Effect = @MainActor @Sendable (Session, BoundArg?) async -> Bool
    public typealias Effects = @MainActor @Sendable (Session, [BoundArg]) async -> Bool
    var effects: [String: Effects] = [:]

    /// Do an effect of the application's own (`show-page`, say) when a command leaves it.
    public func handle(_ effect: String, _ perform: @escaping Effect) { effects[effect] = { await perform($0, $1.first) } }

    /// Say something under the UI (what the application could not do here).
    public func say(_ text: String) { notice = text }

    public init(transport: Transport, core: sending Core, cache: OfflineCache? = nil) {
        let outbox = Outbox.of(cache)
        self.outbox = outbox
        if var http = transport as? HTTPTransport {
            // (every answer says which pairing is in force)
            http.exchange = HearingExchange(inner: http.exchange, outbox: outbox)
            self.transport = http
        } else {
            self.transport = transport
        }
        let room = CoreRoom(core)
        self.room = room
        self.graph = room.another(name: Session.graphThread)
        self.cache = cache
        hasGraph = cache?.syncedAt != nil
        // (the core draws the copy with what waits laid over it)
        room.provide("outbox") { [said = outbox.said] _ in said.withLock { $0.text } }
        outbox.join(self)
        if cache != nil { Task { await outbox.begin() } }
    }

    /// A session of its own beside `other` — over the same transport, its cores of the same
    /// script answered by the same host, the application's effects and live data the same —
    /// with nothing shown and no copy: a tool's in a window of its own (`Designer`).
    init(beside other: Session) {
        transport = other.transport
        outbox = other.outbox
        let room = other.room.another(name: "co.fwoar.moldable.tool")
        self.room = room
        graph = room.another(name: Session.graphThread)
        cache = nil
        foresight = other.foresight
        effects = other.effects
        liveProviders = other.liveProviders
        exploreAddress = other.exploreAddress
        gestureWords = other.gestureWords
        opener = ObjectIdentifier(other)
    }

    /// Whether it was made beside `other` (`init(beside:)`).
    public func isBeside(_ other: Session) -> Bool { opener == ObjectIdentifier(other) }
}

extension Session {
    /// A tool's mode (the browser's `client/mode!`): while it is set its commands are in
    /// force (`co.fwoar.moldable-native.loop/in-mode`), over the session's one loop — a
    /// gadget and a toolbar name them as they name any — and what one of them leaves, the
    /// state it sets and its effects, is the tool's to take (`did`), in the command's turn.
    struct Mode {
        /// {"commands" {name command} "state" {slot value} "holds" {name true}}, as the
        /// tool's own core made it.
        var json: JSON
        /// The tool's panes: a value edited in one is given to its command as any is.
        var panes: [JSON] = []
        var did: @MainActor (JSON) async -> Void
    }
}

// MARK: - Commands run

extension Session {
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

    /// An effect the core left for the host -> whether it drew a tree.
    func perform(_ effect: JSON) async -> Bool {
        let parts = effect.array ?? []
        let what = parts.first?.string ?? ""
        let args = parts.dropFirst().map { BoundArg(json: $0) ?? .value("") }
        let arg = args.first
        if let drew = await write(effect) { return drew }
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
        if frameTree == nil, let kept = await cache?.ask({ $0.frame(name) }) ?? nil, kept.tree.source != nil {
            await showFrame(kept.tree)
            Task { await self.drawFrame(name, kept: kept) }
            return true
        }
        return await drawFrame(name, kept: nil)
    }

    /// A task's answer if it comes within `wait`, else nil (the task goes on).
    static func within<T: Sendable>(_ wait: Duration, _ task: Task<T, Never>) async -> T? {
        let (answers, answer) = AsyncStream.makeStream(of: T?.self)
        let waiting = Task { answer.yield(await task.value) }
        let timer = Task {
            try? await Task.sleep(for: wait)
            answer.yield(nil)
        }
        defer {
            waiting.cancel()
            timer.cancel()
            answer.finish()
        }
        for await first in answers { return first }
        return nil
    }

    private func showFrame(_ made: PaneTree) async {
        await once {
            ($0.frame, $0.frameTree) = (made.source, made)
        } _: {
            (frame, frameTree) = (made.source, made)
        }
    }

    /// The frame from the server, else — the server out of reach — from the copy: the
    /// tree `kept` where it was drawn over the graph the copy still holds, else the
    /// core's own drawing of it. What is drawn is kept for the next launch.
    ///
    /// With no tree kept, the server is waited for `patience` at most where the copy can
    /// draw the frame: then the copy's is shown, and the server's takes its place when it
    /// comes (facts#6191e5bc: a launch does not wait on the server).
    private func drawFrame(_ name: String, kept: OfflineCache.KeptFrame?) async -> Bool {
        func show(_ made: PaneTree) async {
            // (the same tree again changes nothing: nothing is drawn again for it)
            if frameTree.map({ !$0.sameDrawing(as: made) || $0.source != made.source }) ?? true { await showFrame(made) }
            if made != kept?.tree { cache?.later { try? $0.saveFrame(name, made) } }
        }
        let transport = transport
        let asked = Task { () -> Answered in
            do { return .success(try await transport.panes(name: name, state: [:])) } catch { return .failure(error) }
        }
        if kept == nil, drawsFirst, hasGraph, await Self.within(patience, asked) == nil,
            let graph = await readied(), let source = await self.kept(source: name),
            var made = try? await graph.ask({ try $0.panes(source: source) })
        {
            made.source = source
            await show(made)
            Task { [weak self] in
                guard case .success(let served) = await asked.value, let self else { return }
                self.keep(name, served)
                await show(served)
            }
            return true
        }
        do {
            let made = try await asked.value.get()
            keep(name, made)
            await show(made)
            return true
        } catch {
            if let kept, kept.version != nil, kept.version == (await cache?.ask { $0.snapshotVersion } ?? nil) {
                takeUp()  // (the server is out of reach: the page will be asked of the copy next)
                return true
            }
            if let graph = await readied(), let source = await self.kept(source: name),
                let made = try? await graph.ask({ try $0.panes(source: source) })
            {
                var made = made
                made.source = source
                await show(made)
                return true
            }
            // (a tree kept over an older copy is better than none)
            if kept != nil { return true }
            notice = "Couldn't load the window's frame (\(name)). \(plainly(error))"
            return false
        }
    }

}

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
    let core: Core
    public let cache: OfflineCache?
    /// Whether the tree shown was drawn from the copy, the server not answering.
    public private(set) var offline = false
    /// Whether the core holds a copy of the graph (synced, or kept from before).
    public private(set) var hasGraph = false
    /// Told each tree the server sends (a UI's name, its tree): where an application
    /// keeps what came with it (`PaneTree.extras`), to draw it again offline.
    @ObservationIgnored public var received: ((String, PaneTree) -> Void)?

    public private(set) var uis: [UIEntry] = []
    public private(set) var name: String?
    public private(set) var tree: PaneTree? { didSet { inheritTable() } }
    public private(set) var state: JSON = [:]
    /// What can be done where the session is: the shown view's command table over its
    /// frame's (CLIM's inheritance, `co.fwoar.moldable-native.loop/inherit`) — a view
    /// the application makes itself, with no table, still has the frame's (its router's
    /// commands, by which every address is followed). Nil before anything is shown.
    public private(set) var commandTable: JSON?
    /// What the session could not do, said to the person (an effect this port does
    /// not do yet, an argument it cannot ask for yet, a server's refusal).
    public internal(set) var notice: String? { didSet { retry = nil } }
    /// What trying again would do, where what the notice says is a drawing that failed
    /// (offered beside it as Retry); nil for any other notice.
    public internal(set) var retry: (@MainActor () async -> Void)?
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
    public var frameTree: PaneTree? { didSet { inheritTable() } }
    /// The part of the page an address pointed at (its fragment), for the view to
    /// scroll to once it is drawn.
    public private(set) var fragment: String?
    /// How many times something has been pointed at: a view scrolls when this changes,
    /// so pointing at the same place again scrolls again.
    public private(set) var pointings = 0
    /// The id of the heading being read: the last one scrolled up to the top of the view,
    /// else the first (what the browser's :scroll-observer provides as :reading). A
    /// heading index follows it.
    public internal(set) var reading: String?
    /// Where each heading drawn is, from the top of the scroll (headings report it).
    @ObservationIgnored var headingTops: [String: Double] = [:]
    /// The address shown (its path, and its fragment if it had one), as the browser's
    /// address bar would say it: what a link followed went to, or where the route table
    /// shows a command that ran (`co.fwoar.moldable-native.loop/executed`). Nil before
    /// anything is shown, or when what is shown has no address.
    public private(set) var address: String?
    /// Opens an address in a new window (the application's: SwiftUI's `openWindow`):
    /// what `open-window` does. Nil where there is only one window (a phone), and the
    /// address is then followed here.
    @ObservationIgnored public var openWindow: (@MainActor (String) -> Void)?
    /// The addresses shown before this one, the most recent last; and those gone back
    /// from, to go forward to again.
    public private(set) var backList: [String] = []
    public private(set) var forwardList: [String] = []
    /// The name of the application's frame document, for `loadFrame` to try again.
    private var frameName: String?
    /// Which redraw is the latest: an answer to an earlier one is dropped.
    private var generation = 0
    /// Counts what changes the address (an address followed, a command with a route): one
    /// overtaken by a later one, as a slow page is by the next tapped, does not write
    /// its address when it ends — the address stays what is shown. It changes as a
    /// navigation begins, and at nothing else (not a redraw, not a retry): a view that
    /// must show what the reader went to — a phone's split view, its page column —
    /// follows this, and nothing else.
    public private(set) var navigation = 0
    /// An object the command loop wants and was not given: it is pointed at
    /// (`accepting` names its type, and a gesture answers it). Nil at the top level,
    /// where gestures run commands.
    public internal(set) var wanted: Wanted?
    /// The sheet asking for a command's arguments, all at once: the view that :accepts
    /// the command, or a field for each. Nil when nothing is asked.
    public internal(set) var asking: Asking?
    /// What the gadgets of the sheet hold, by the name each provides it under (a live
    /// source's name): read when the sheet is accepted.
    public internal(set) var live: [String: String] = [:]
    /// The question a command asks before it runs (its :confirm), or nil.
    public internal(set) var confirming: Confirming?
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
    public typealias Effect = @MainActor (Session, JSON?) async -> Bool
    public typealias Effects = @MainActor (Session, [JSON]) async -> Bool
    var effects: [String: Effects] = [:]

    /// Do an effect of the application's own (`show-page`, say) when a command leaves it.
    public func handle(_ effect: String, _ perform: @escaping Effect) { effects[effect] = { await perform($0, $1.first) } }

    /// Say something under the UI (what the application could not do here).
    public func say(_ text: String) { notice = text }

    /// Show a tree the application made itself (what it draws with no document:
    /// the wiki's gallery of its UIs), in place of the UI shown.
    public func present(_ made: PaneTree) {
        generation += 1
        answers = [:]
        tree = made
        fragment = nil
        forgetReading()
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
            notice = "The offline copy couldn't be read. \(plainly(error))"
            return false
        }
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

    /// Show a UI, in its initial state (or `state` over it).
    public func show(_ name: String, state: JSON = [:]) async {
        self.name = name
        self.state = state
        notice = nil
        fragment = nil
        forgetReading()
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
            received?(name, tree)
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
                    notice = offlineNotice(error)
                } catch {
                    notice = "Couldn't draw this from the offline copy. \(plainly(error))"
                }
            } else {
                notice = "Couldn't show this. \(plainly(error))"
            }
            retry = { [weak self] in await self?.redraw() }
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
        guard let table = commandTable else { return }
        await run(command, given: given, table: table, fromAddress: false)
    }

    func run(_ command: JSON, given: [String: JSON] = [:], table: JSON, fromAddress: Bool) async {
        if !fromAddress { navigation += 1 }
        let mine = navigation
        do {
            let out = try core.run(table: table, command: command, given: .object(given), state: state)
            if let asking = out["asking"] {
                await ask(asking, command: command, given: given, fromAddress: fromAddress)
                return
            }
            if let wanting = out["wanting"] {
                want(wanting, command: command, given: given, fromAddress: fromAddress)
                return
            }
            if let question = out["confirming"] {
                confirming = Confirming(
                    question: question["question"]?.string ?? "", doc: question["doc"]?.string ?? "",
                    values: (question["values"]?.array ?? []).map(\.text).filter { !$0.isEmpty },
                    command: command, given: given, fromAddress: fromAddress)
                notice = nil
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
            if !fromAddress, mine == navigation { addressed(command, given: given, table: table) }
        } catch {
            notice = plainly(error)
        }
    }

    /// An effect the core left for the host -> whether it drew a tree.
    private func perform(_ effect: JSON) async -> Bool {
        let parts = effect.array ?? []
        let what = parts.first?.string ?? ""
        let arg: JSON? = parts.count > 1 ? parts[1] : nil
        if let perform = effects[what] { return await perform(self, Array(parts.dropFirst())) }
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
        case "open-window":
            // its page in a window of its own; with one window, here
            if let object = arg?["object"]?.string, frame != nil {
                let target = arg?["href"]?.string ?? "/" + object
                guard let openWindow else { return await follow(target) }
                openWindow(target)
                return false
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

// MARK: - The heading being read, and pointing

extension Session {
    /// Do an effect of the application's own that takes all its arguments (a reply: the
    /// object and what is said), each as the core bound it.
    public func handle(arguments effect: String, _ perform: @escaping Effects) { effects[effect] = perform }

    /// Point at a part of what is drawn (a heading's id, a note): the view scrolls to it.
    public func point(at fragment: String) {
        self.fragment = fragment
        pointings += 1
    }

    /// A heading drawn says where it is, from the top of the scroll: the heading being
    /// read is the last one at or above `line`, else the first.
    public func heading(_ id: String, isAt top: Double, line: Double = 96) {
        headingTops[id] = top
        let above = headingTops.filter { $0.value <= line }.max { $0.value < $1.value }?.key
        let next = above ?? headingTops.min { $0.value < $1.value }?.key
        if next != reading { reading = next }
    }

    /// Something else is shown: no heading is being read until its own say where they are
    /// (a redraw of the same UI keeps what was read: its headings report only when they move).
    func forgetReading() {
        headingTops = [:]
        reading = nil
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
            received?(name, made)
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
            notice = "Couldn't load the window's frame (\(name)). \(plainly(error))"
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
        guard let frame, let table = commandTable else {
            notice = "no route table to follow \(shownAt) by"
            return false
        }
        do {
            guard let command = try core.address(table: table, frame: frame, path: path) else {
                notice = "nothing is at \(path)"
                return false
            }
            navigation += 1
            let mine = navigation
            await run(command, table: table, fromAddress: true)
            guard mine == navigation else { return false }
            address = shownAt
            if let fragment = url.fragment { point(at: fragment) }
            return true
        } catch {
            notice = plainly(error)
            return false
        }
    }
}

extension Session {
    /// The command table again, the view's over the frame's, when either changes.
    fileprivate func inheritTable() {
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
}

// MARK: - A tree not shown

extension Session {
    public func refreshListing() async {
        do {
            uis = try await transport.listing()
            try? cache?.saveListing(uis)
        } catch {
            if let kept = cache?.listing {
                uis = kept
                offline = true
                notice = offlineNotice(error)
            } else {
                notice = "Couldn't list the UIs. \(plainly(error))"
                retry = { [weak self] in await self?.refreshListing() }
            }
        }
    }

    /// What is said while the tree shown was drawn from the copy, and why: what went
    /// wrong asking the server (it is not the same to fix a server that is down, a device
    /// not paired, a network that refuses).
    func offlineNotice(_ error: Error) -> String {
        let when = cache?.syncedAt.map { " of \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        return "Offline: reading the copy\(when). \(plainly(error))"
    }

    /// A UI's pane tree in a state, not shown (a card, a sheet's view): the server's,
    /// else — the server out of reach — the core's from the copy, where it has one.
    public func panes(_ name: String, state: JSON) async throws -> PaneTree {
        do {
            let tree = try await transport.panes(name: name, state: state)
            if let source = tree.source { try? cache?.saveSource(name, source) }
            received?(name, tree)
            return tree
        } catch {
            guard hasGraph, let source = cache?.source(name) else { throw error }
            var tree = try core.panes(source: source, state: state)
            tree.source = source
            return tree
        }
    }
}

extension Session {
    /// A command the route table has a row for: its address is the one shown, as the
    /// browser's address follows it (once in the history, unless it says to replace).
    fileprivate func addressed(_ command: JSON, given: [String: JSON], table: JSON) {
        guard let frame,
            let at = try? core.executed(table: table, frame: frame, command: command, given: .object(given)),
            let path = at["path"]?.string, path != address
        else { return }
        if at["history"]?.string != "replace", let address {
            backList.append(address)
            forwardList = []
        }
        address = path
    }
}

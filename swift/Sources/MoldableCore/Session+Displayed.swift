import Foundation

/// Non-observed scroll-offset map owned by one displayed screen, discarded
/// automatically whenever `Session.displayed` transitions to a new screen.
public final class HeadingMap {
    var tops: [String: Double] = [:]
    public init() {}

    func current(at line: Double) -> String? {
        let above = tops.filter { $0.value <= line }.max { $0.value < $1.value }?.key
        return above ?? tops.min { $0.value < $1.value }?.key
    }
}

/// Observed scroll state owned by one displayed screen so scrolling updates
/// `reading` or `fragment` without reassigning `Session.displayed`.
@MainActor
@Observable
public final class ScreenScrollState {
    public var fragment: String?
    public var reading: String?
    @ObservationIgnored let headingMap = HeadingMap()

    public init(fragment: String? = nil, reading: String? = nil) {
        self.fragment = fragment
        self.reading = reading
    }
}

/// A UI as it was drawn, for a view its inspectors left pending to be asked of
/// (`Session.view`): which UI, in what state, over what.
public struct DrawnUI: Sendable, Equatable {
    public let name: String
    public let state: JSON
    /// What the store said the UI was drawn over (the tree's "basis"); nil where it said nothing.
    public let basis: JSON?
    public let source: String?
    /// Drawn by the core, from the copy.
    public let offline: Bool
    /// The core that drew it then, where that is known: what is asked of it is asked over
    /// the graph it was drawn over, though a newer one has been taken up since.
    var graph: CoreRoom?

    public init(name: String, tree: PaneTree, offline: Bool = false) {
        self.name = name
        self.state = tree.state
        self.basis = tree.extras["basis"]
        self.source = tree.source
        self.offline = offline
    }

    /// As the core is told it.
    func json(withSource source: String? = nil) -> JSON {
        var o: [String: JSON] = ["name": .string(name), "state": state, "offline": .bool(offline)]
        if let basis { o["basis"] = basis }
        if let source { o["source"] = .string(source) }
        return .object(o)
    }
}

/// An object described (the framework's `describe`): what it is called, and the UI
/// `describe` drawn for it.
public struct DescribedObject: Identifiable, Sendable {
    public let object: String
    public let title: String
    public let tree: PaneTree
    public var id: String { object }

    public init(object: String, title: String, tree: PaneTree) {
        self.object = object
        self.title = title
        self.tree = tree
    }
}

/// What is being molded in place, in the server's designer: a view (the framework's
/// `design`: the view — one there is, or a new one of the object's kind — and the object
/// in hand, at the address the web's "✎ design this view" and "+ view" links have, which
/// the core says), or a UI document by its name (`design-ui`: one there is, or a new one
/// of that name).
public struct MoldedView: Identifiable, Sendable, Equatable {
    public let view: String
    public let object: String
    /// The designer's address at the server.
    public let address: String
    public var id: String { address }

    public init(view: String, object: String, address: String) {
        self.view = view
        self.object = object
        self.address = address
    }

    /// `/ui/<name>?design=1`: the designer on a UI document (a view's is `view:<tag>`).
    public init(document name: String) {
        self.view = name
        self.object = ""
        self.address = "/ui/" + Self.enc(name) + "?design=1"
    }

    private static func enc(_ text: String) -> String {
        var unreserved = CharacterSet.alphanumerics
        unreserved.insert(charactersIn: "-._~:")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}

/// What a `Session` currently displays: one sum type so screen transitions atomically
/// replace all per-screen state (`offline`, `tested`, `scroll`, and custom
/// screen models) without parallel fields or static side-tables.
public enum DisplayedScreen {
    public struct Empty {
        public var offline: Bool
        public let scroll: ScreenScrollState

        @MainActor
        public init(fragment: String? = nil, offline: Bool = false) {
            self.offline = offline
            self.scroll = ScreenScrollState(fragment: fragment)
        }
    }

    public struct Document {
        public var name: String
        public var state: JSON
        public var tree: PaneTree?
        public var offline: Bool
        /// The core that drew it from the copy, and nothing another graph says is mixed with
        /// it while it is shown; nil where the server drew it.
        var graph: CoreRoom?
        public var tested: JSON
        /// Which commands that say `:when` apply in the state shown ({name true}), as the
        /// server said when it was asked with that state; nil until it has (the tree's
        /// own answer, of when it was drawn, stands meanwhile).
        public var holds: JSON?
        /// The same answers for what the views asked for since present (`Session.view`),
        /// laid over those of the tree: its inspectors left them pending, and asked nothing
        /// about them.
        var viewsTested: JSON = [:]
        /// Which drawing this is: another each time a tree is shown, the same while only
        /// what was answered about it changes.
        public let drawing: Int
        @MainActor private static var drawings = 0
        public let scroll: ScreenScrollState

        @MainActor
        public init(
            name: String,
            state: JSON = [:],
            tree: PaneTree? = nil,
            offline: Bool = false,
            tested: JSON = [:],
            fragment: String? = nil,
            reading: String? = nil,
            scroll: ScreenScrollState? = nil
        ) {
            Self.drawings += 1
            self.drawing = Self.drawings
            self.name = name
            self.state = state
            self.tree = tree
            self.offline = offline
            self.tested = tested
            self.scroll = scroll ?? ScreenScrollState(fragment: fragment, reading: reading)
        }
    }

    public struct Custom {
        public var tree: PaneTree
        public var model: AnyObject?
        public var offline: Bool
        public let scroll: ScreenScrollState

        @MainActor
        public init(
            tree: PaneTree,
            model: AnyObject? = nil,
            offline: Bool = false,
            fragment: String? = nil,
            reading: String? = nil,
            scroll: ScreenScrollState? = nil
        ) {
            self.tree = tree
            self.model = model
            self.offline = offline
            self.scroll = scroll ?? ScreenScrollState(fragment: fragment, reading: reading)
        }
    }

    case empty(Empty)
    case document(Document)
    case custom(Custom)

    public var tree: PaneTree? {
        switch self {
        case .empty: nil
        case .document(let d): d.tree
        case .custom(let c): c.tree
        }
    }

    /// What the server said of the commands that have a `:when`, in the state shown
    /// (`Document.holds`); nil where it has said nothing, or no document is shown.
    public var holds: JSON? {
        if case .document(let d) = self { return d.holds }
        return nil
    }

    public var state: JSON {
        if case .document(let d) = self { return d.state }
        return [:]
    }

    /// The answers the interaction model reads (`Session.applying`).
    var applying: JSON {
        guard case .document(let d) = self else { return ["commands": tree?.enabledCommands ?? [:]] }
        var all = d.tested.object ?? [:]
        all["commands"] = d.holds ?? d.tree?.enabledCommands ?? [:]
        return JSON.object(all).answers(with: d.viewsTested)
    }

    public var scroll: ScreenScrollState {
        switch self {
        case .empty(let e): e.scroll
        case .document(let d): d.scroll
        case .custom(let c): c.scroll
        }
    }
}

extension Session {
    public typealias Displayed = DisplayedScreen

    /// Projections of `displayed` (read-only: every transition goes through `displayed`).
    public var name: String? {
        if case .document(let d) = displayed { return d.name }
        return nil
    }

    public var tree: PaneTree? { displayed.tree }

    public var state: JSON { displayed.state }

    /// Whether the tree shown was drawn from the copy, the server not answering.
    public var offline: Bool {
        switch displayed {
        case .empty(let e): e.offline
        case .document(let d): d.offline
        case .custom(let c): c.offline
        }
    }

    /// The translators that ask the graph, answered for the objects shown ({id
    /// {object answer}}): by the core over the copy of the graph.
    public var tested: JSON {
        if case .document(let d) = displayed { return d.tested }
        return [:]
    }

    /// The answers the interaction model reads: the tested translators' (`tested`) and,
    /// under "commands", which commands that say `:when` apply in the state shown
    /// ({name true}) — what the server said when it was last asked about this state
    /// (`Transport.applicable(name:objects:state:)`), else what the tree came with,
    /// drawn in that state.
    public var applying: JSON { displayed.applying }

    /// The part of the page an address pointed at (its fragment), for the view to
    /// scroll to once it is drawn.
    public var fragment: String? { displayed.scroll.fragment }

    /// The id of the heading being read: the last one scrolled up to the top of the view,
    /// else the first (what the browser's `:scroll-observer` provides as `:reading`).
    public var reading: String? {
        if case .empty = displayed { return nil }
        return displayed.scroll.reading
    }

    /// Typed model owned by the currently displayed `.custom` screen (nil elsewhere).
    public func customModel<T: AnyObject>(as type: T.Type = T.self) -> T? {
        if case .custom(let c) = displayed { return c.model as? T }
        return nil
    }

    /// Point at a part of what is drawn (a heading's id, a note): the view scrolls to it.
    public func point(at fragment: String) {
        displayed.scroll.fragment = fragment
        pointings += 1
    }

    func markOffline() {
        switch displayed {
        case .empty(var e):
            e.offline = true
            displayed = .empty(e)
        case .document(var d):
            d.offline = true
            displayed = .document(d)
        case .custom(var c):
            c.offline = true
            displayed = .custom(c)
        }
    }

    func markOnline() {
        switch displayed {
        case .empty(var e) where e.offline:
            e.offline = false
            displayed = .empty(e)
        case .custom(var c) where c.offline:
            c.offline = false
            displayed = .custom(c)
        default:
            break
        }
    }

    /// How far below the top of the scroll a heading is read from, in points.
    public nonisolated static let readingLine: Double = 96

    /// The heading being read, where what is drawn knows it (a document drawn a part at a
    /// time, whose headings are not all there to say where they are).
    public func isReading(_ id: String) {
        if case .empty = displayed { return }
        if displayed.scroll.reading != id { displayed.scroll.reading = id }
    }

    /// A heading drawn says where it is, from the top of the scroll: the heading being
    /// read is the last one at or above `line`, else the first.
    public func heading(_ id: String, isAt top: Double, line: Double = Session.readingLine) {
        if case .empty = displayed { return }
        let scroll = displayed.scroll
        scroll.headingMap.tops[id] = top
        let next = scroll.headingMap.current(at: line)
        if next != scroll.reading { scroll.reading = next }
    }

    /// Show a tree the application made itself (what it draws with no document:
    /// the wiki's Ask, or the graph explorer), in place of the UI
    /// shown, owning `model` inside `displayed` until another screen replaces it.
    public func present(_ made: PaneTree, model: AnyObject? = nil) async {
        generation += 1
        let mine = generation
        let next = Displayed.custom(Displayed.Custom(tree: made, model: model, offline: offline))
        await once(while: mine == generation) {
            ($0.displayed, $0.arriving) = (next, true)
        } _: {
            displayed = next
        }
    }
}

extension JSON {
    /// Answers ({id {object answer}}, {"commands" {name true or {object true}}}) with
    /// `more` laid over them, object by object: a command that applies whatever it is
    /// given still does.
    func answers(with more: JSON) -> JSON {
        guard case .object(var all) = self, let more = more.object else { return self }
        for (key, answer) in more {
            if let held = all[key], held.object != nil, answer.object != nil {
                all[key] = held.answers(with: answer)
            } else if all[key]?.bool != true {
                all[key] = answer
            }
        }
        return .object(all)
    }
}

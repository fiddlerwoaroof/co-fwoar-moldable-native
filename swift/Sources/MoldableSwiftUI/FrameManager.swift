import MoldableCore
import SwiftUI

/// What a concrete pane is given besides its abstract pane: the session (the one
/// command loop) and the way to draw a child pane. A pane is built on these as a
/// component is built on its capabilities: it runs commands through the session
/// and draws children through the frame manager, and reaches nothing else.
@MainActor
public struct PaneContext {
    public let session: Session
    public let manager: FrameManager
    /// Which of a `columns` pane's cards this is drawn in (0 the first), where it is
    /// drawn in one: a gesture made in it says so, and an object it opens in the next
    /// card replaces what was to its right (as the browser's `data-depth`).
    public var depth: Int?
    /// The object open in the card to the right of this one, where there is one: shown
    /// chosen wherever this card presents it (as a column browser shows its selection).
    public var opened: String?
    /// The UI these panes are of, where it is not the one the session shows (a sheet's, a
    /// card's): what a view left pending in them is asked of.
    public var drawn: DrawnUI?
    /// Whether each node of the document drawn here says where it is (`DrawnPlaces`): a
    /// designer's canvas, where a click selects one.
    var saysPlaces = false

    /// A context to draw panes in for `session`, by `manager` (a tree shown apart from the
    /// frame: a sheet's).
    public init(session: Session, manager: FrameManager, depth: Int? = nil, opened: String? = nil, drawn: DrawnUI? = nil) {
        self.session = session
        self.manager = manager
        self.depth = depth
        self.opened = opened
        self.drawn = drawn
    }

    /// What a gesture made here says beyond its object: the card it was made in.
    public var given: [String: JSON] { depth.map { ["depth": .number(Double($0))] } ?? [:] }

    /// Draw a child pane, as the frame manager resolves it.
    public func draw(_ pane: JSON) -> AnyView { manager.view(for: pane, in: self) }

    /// Run a gadget's command (a tab, a ✕, a menu): through the one loop.
    public func run(_ command: JSON, given: [String: JSON] = [:]) {
        Task { await session.run(command, given: given) }
    }

    /// Follow a link drawn here: a presentation's is the select gesture on it, a note's
    /// brings the note up, an address outside the application opens beside it, and any
    /// other is an address inside it, through the route table.
    public func open(_ url: URL) -> OpenURLAction.Result {
        switch url.scheme {
        case "moldable-note":
            session.point(at: "fn-" + (url.absoluteString.dropFirst("moldable-note:".count).removingPercentEncoding ?? ""))
            return .handled
        case PresentationLink.scheme:
            if let p = PresentationLink.presentation(in: url) {
                let given = self.given
                Task { await session.gesture("select", on: p, given: given) }
            }
            return .handled
        case "http", "https", "mailto":
            return .systemAction
        default:
            Task { await session.follow(url.relativeString) }
            return .handled
        }
    }
}

/// Something done with a passage of text selected: its title and symbol in the
/// selection's menu, when it applies, and what it runs, given the passage.
public struct SelectionAction: Sendable {
    public var title: String
    public var systemImage: String
    public var isEnabled: @MainActor @Sendable (PaneContext) -> Bool
    public var run: @MainActor @Sendable (String, PaneContext) -> Void
    public init(
        _ title: String,
        systemImage: String,
        isEnabled: @escaping @MainActor @Sendable (PaneContext) -> Bool = { _ in true },
        run: @escaping @MainActor @Sendable (String, PaneContext) -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isEnabled = isEnabled
        self.run = run
    }
}

/// One hit returned by a sidebar's search, followed by its address when chosen.
public struct SidebarSearchHit: Equatable, Hashable, Sendable {
    public var title: String
    public var subtitle: String?
    public var address: String

    public init(title: String, subtitle: String? = nil, address: String) {
        self.title = title
        self.subtitle = subtitle
        self.address = address
    }
}

/// A native search capability offered in a sidebar (`UISearchController` on iOS/iPadOS,
/// `NSSearchField` on macOS).
public struct SidebarSearch {
    public var placeholder: String
    public var run: @MainActor (String, PaneContext) async throws -> [SidebarSearchHit]

    public init(
        placeholder: String,
        run: @escaping @MainActor (String, PaneContext) async throws -> [SidebarSearchHit]
    ) {
        self.placeholder = placeholder
        self.run = run
    }
}

/// The SwiftUI port's frame manager (CLIM's): which concrete view draws which kind of
/// abstract pane. `register` is the counterpart of the framework's `register!`; a
/// pane with no concrete view here is drawn as its HTML island, or — a pane the
/// framework draws natively but this port does not know — as its children.
@MainActor
public final class FrameManager {
    public typealias Maker = @MainActor (JSON, PaneContext) -> AnyView
    private var makers: [String: Maker] = [:]
    /// What the application adds to drawing Markdown (its dialect's own nodes).
    public let markdown = MarkdownExtensions()
    /// What a presentation in a run of text shows before it is followed, where the
    /// pointer rests on it (the application's: nil for one it does not preview).
    public var preview: (@MainActor (JSON, PaneContext) -> AnyView?)?
    /// What can be done with text selected in what is shown (the application's: the
    /// wiki annotates and highlights a passage), offered in the selection's own menu,
    /// beside Copy.
    public var selectionActions: [SelectionAction] = []
    /// Context-aware selection actions (preferred over static `selectionActions` so each
    /// session's inherited command table can drive and override the menu).
    public var selectionActionsFor: (@MainActor (PaneContext) -> [SelectionAction])?

    public func selectionActions(in ctx: PaneContext) -> [SelectionAction] {
        selectionActionsFor?(ctx) ?? selectionActions
    }

    public init() {}

    /// The concrete view for a kind of pane (its tag).
    public func register(_ tag: String, _ make: @escaping Maker) { makers[tag] = make }

    private var sidebars: [String: @MainActor (JSON) -> [SidebarSection]] = [:]
    private var sidebarTitles: [String: @MainActor (JSON) -> String?] = [:]
    private var sidebarSearches: [String: @MainActor (JSON) -> SidebarSearch?] = [:]

    /// What a kind of pane is in a sidebar: sections of links, drawn as the platform's
    /// own (collapsible sections, rows chosen) where the pane is in a frame's aside.
    public func registerSidebar(_ tag: String, _ make: @escaping @MainActor (JSON) -> [SidebarSection]) {
        sidebars[tag] = make
    }

    /// The sections a pane is in a sidebar, if its kind says.
    public func sidebar(for pane: JSON) -> [SidebarSection]? { sidebars[pane.tag].map { $0(pane) } }

    /// What a kind of pane names the sidebar itself (the wordmark's title on iOS/iPadOS),
    /// instead of drawing a web header box inside the list.
    public func registerSidebarTitle(_ tag: String, _ make: @escaping @MainActor (JSON) -> String?) {
        sidebarTitles[tag] = make
    }

    /// The sidebar title a pane supplies, if its kind says (`Some(nil)` consumes the pane
    /// without setting a title).
    public func sidebarTitle(for pane: JSON) -> String?? { sidebarTitles[pane.tag].map { $0(pane) } }

    /// What a kind of pane offers as the sidebar's native search field.
    public func registerSidebarSearch(_ tag: String, _ make: @escaping @MainActor (JSON) -> SidebarSearch?) {
        sidebarSearches[tag] = make
    }

    /// The native sidebar search a pane supplies, if its kind says.
    public func sidebarSearch(for pane: JSON) -> SidebarSearch? { sidebarSearches[pane.tag].flatMap { $0(pane) } }

    /// Whether this port draws a kind of pane natively.
    public func draws(_ tag: String) -> Bool { makers[tag] != nil }

    public func view(for pane: JSON, in ctx: PaneContext) -> AnyView {
        // what a view drew of an object presents it, all of it ("presents", the innermost first)
        let own = pane["unsent"]?.bool == true ? AnyView(drawn(pane, in: ctx).modifier(Unsent())) : drawn(pane, in: ctx)
        let made = (pane["presents"]?.array ?? []).filter(\.isPresentation).reduce(own) {
            AnyView($0.modifier(Region(presentation: $1, ctx: ctx)))
        }
        guard ctx.saysPlaces, let path = pane["path"], path.array != nil else { return made }
        return AnyView(
            InItsPlace(pane: pane, made: made)
                .transformAnchorPreference(key: DrawnPlaces.self, value: .bounds) { $0[path] = $1 })
    }

    private func drawn(_ pane: JSON, in ctx: PaneContext) -> AnyView {
        // a behaviour asks the browser's script for what it adds: a port has no script,
        // and draws what the behaviour stands for, if anything, itself
        if pane.kind == "behaviour" || pane["hidden"]?.bool == true { return AnyView(EmptyView()) }
        if let html = pane.html {
            // nothing to read: nothing drawn (a view with no rows, a place left empty)
            if Island.plain(html).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return AnyView(EmptyView()) }
            // (inside a view that has a table of its own, the pane says so: "views")
            let views = (pane["views"]?.array ?? []).compactMap(\.string)
            return AnyView(Island(html: html, ctx: ctx, views: views))
        }
        if let make = makers[pane.tag] {
            // a view that follows its source is kept current while it is shown (Follow.swift)
            if pane["follow"] != nil { return AnyView(FollowedPane(pane: pane, ctx: ctx, make: make)) }
            return make(pane, ctx)
        }
        if let gadget = pane["gadget"] { return AnyView(GadgetView(gadget, label: pane["label"]?.string, ctx: ctx)) }
        if let form = pane["form"] { return AnyView(FormView(form: form, ctx: ctx)) }
        if !pane.children.isEmpty { return AnyView(StackPane(pane: pane, ctx: ctx)) }
        return AnyView(Text("‹\(pane.tag)›").foregroundStyle(.secondary).font(.caption.monospaced()))
    }

    /// The framework's components, drawn with SwiftUI (Panes.swift).
    public static func standard() -> FrameManager {
        let m = FrameManager()
        m.registerStandardPanes()
        return m
    }
}

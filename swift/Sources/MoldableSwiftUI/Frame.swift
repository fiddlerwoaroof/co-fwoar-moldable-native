import MoldableCore
import SwiftUI

// A frame drawn natively: the application's frame document (the wiki's shell) made of
// parts named for what they are — a `sidebar`, the `main` column, a `rail`, and the
// `place`s the UI shown is put in (PaneTree.placing). Its sidebar, where it has one, is
// drawn by the platform's own sidebar controller beside the main column (`UIKitShell`
// on iOS/iPadOS, `AppKitShell` on macOS), its rail as the window's inspector.

extension FrameManager {
    func registerFramePanes() {
        for part in FrameParts.tags { register(part) { p, c in AnyView(FramePartPane(pane: p, ctx: c)) } }
        register("links") { p, c in AnyView(LinksPane(pane: p, ctx: c)) }
        // the browser's bar of the commands in force: a port's toolbar is its platform's,
        // made of the rows it follows (`Session.toolbarRows`, `toolbarCommands`)
        register("toolbar") { _, _ in AnyView(EmptyView()) }
        registerSidebar("links") { pane in
            let items: [SidebarItem] = (pane.props["items"]?.array ?? []).compactMap { item in
                guard let label = item[0]?.string, let address = item[1]?.string else { return nil }
                return SidebarItem(
                    title: AttributedString(label),
                    address: address,
                    key: item[2]?.string,
                    follows: pane["follows"]?.string
                )
            }
            return items.isEmpty ? [] : [SidebarSection(title: "", items: items)]
        }
    }
}

/// A part of a frame — its sidebar, main column or rail, or a place: what is in it, one
/// under another. A place for data is the browser's, and a hidden place waits for
/// something to be put in it: neither is drawn — unless a region was placed there.
struct FramePartPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        if FrameParts.isUndrawn(pane) || pane.children.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A row of links, each followed through the application's routes; side by side
/// where they fit, else one under another.
struct LinksPane: View {
    let pane: JSON
    let ctx: PaneContext

    /// The pane's links as entries a session marks one of (`Session.marked`): where each
    /// goes, and — where the pane follows a live source, the router's `:current` — what
    /// that source calls it (the link's key).
    static func entries(of pane: JSON) -> [(address: String, key: String?, follows: String?)] {
        let follows = pane["follows"]?.string
        return (pane.props["items"]?.array ?? []).compactMap { item in
            guard item[0]?.string != nil, let address = item[1]?.string else { return nil }
            return (address, item[2]?.string, follows)
        }
    }

    /// The address of the link to what is shown, where the pane follows what is: nil
    /// for one that follows nothing.
    @MainActor static func activeAddress(in pane: JSON, session: Session) -> String? {
        guard pane["follows"]?.string != nil else { return nil }
        let entries = entries(of: pane)
        return session.marked(among: entries.map { ($0.key, $0.follows) }).map { entries[$0].address }
    }

    var body: some View {
        let items: [(label: String, address: String)] = (pane.props["items"]?.array ?? []).compactMap { item in
            guard let label = item[0]?.string, let address = item[1]?.string else { return nil }
            return (label, address)
        }
        let active = Self.activeAddress(in: pane, session: ctx.session)
        let links = ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            let current = item.address == active
            Button {
                Task { _ = await ctx.session.follow(item.address) }
            } label: {
                Text(item.label)
                    .fontWeight(current ? .semibold : .regular)
                    .underline(current)
                    .foregroundStyle(.tint)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fingerSized(alignment: .leading)
            .accessibilityAddTraits(current ? .isSelected : [])
        }
        // as many to a line as fit, the rest on the next: a narrow sidebar (a phone's)
        // wraps them rather than giving each a line of its own
        WrappingRow(spacing: 12) { links }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Its views left to right, wrapping onto a new line where the next does not fit.
struct WrappingRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let lines = Self.lines(subviews, width: width, spacing: spacing)
        let height = lines.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(lines.count - 1, 0))
        let used = lines.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in Self.lines(subviews, width: bounds.width, spacing: spacing) {
            var x = bounds.minX
            for i in line.indices {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    static func lines(_ subviews: Subviews, width: CGFloat, spacing: CGFloat) -> [Line] {
        var lines: [Line] = [Line()]
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let needed = lines[lines.count - 1].indices.isEmpty ? size.width : lines[lines.count - 1].width + spacing + size.width
            if needed > width, !lines[lines.count - 1].indices.isEmpty {
                lines.append(Line())
            }
            var line = lines[lines.count - 1]
            line.width = line.indices.isEmpty ? size.width : line.width + spacing + size.width
            line.height = max(line.height, size.height)
            line.indices.append(i)
            lines[lines.count - 1] = line
        }
        return lines.filter { !$0.indices.isEmpty }
    }
}

/// A section of a sidebar: a heading and its links, each followed by its address.
public struct SidebarSection: Equatable, Sendable {
    public var title: String
    public var items: [SidebarItem]
    public init(title: String, items: [SidebarItem]) {
        self.title = title
        self.items = items
    }
}

public struct SidebarItem: Equatable, Hashable, Sendable {
    public var title: AttributedString
    public var subtitle: String?
    public var systemImage: String?
    /// Where it goes (and what names the item to the platform's sidebar).
    public var address: String
    /// What the live source it follows calls it (a link's key, a page's ref): the item
    /// is chosen while that source names it (`Session.marked`).
    public var key: String?
    /// The live source it follows (its pane's "follows": the router's `:current`), if any.
    public var follows: String?

    public init(
        title: AttributedString,
        subtitle: String? = nil,
        systemImage: String? = nil,
        address: String,
        key: String? = nil,
        follows: String? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.address = address
        self.key = key
        self.follows = follows
    }
}

/// A pane drawn in a scroll view that goes to what an address points at (the
/// session's fragment) once it is drawn.
extension EnvironmentValues {
    /// Brings a place on the page (a view's id) to the top of the page's scroll, quickly
    /// animated so it is seen to move (there is more above): what a part drawn in a
    /// `FollowingScroll` asks for when what it shows should be framed — the inspector's
    /// columns, once an object is opened. Nil outside one.
    @Entry public var revealInPage: (@MainActor (String) -> Void)?
}

public struct FollowingScroll<Content: View>: View {
    let session: Session
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var places = PagePlaces()

    public init(session: Session, @ViewBuilder content: () -> Content) {
        self.session = session
        self.content = content()
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content.environment(\.revealInPage) { id in
                    places.go(to: id, by: proxy, animation: reduceMotion ? nil : .snappy(duration: 0.3))
                }
                .environment(\.pagePlaces, places)
                .mainScroll(session)
            }
            .modifier(LetsGo(places: places))
            .onChange(of: session.pointings) { _, _ in
                if let id = session.fragment { places.go(to: id, by: proxy, animation: reduceMotion ? nil : .default) }
            }
            .onChange(of: session.tree) { _, _ in
                if let id = session.fragment {
                    places.go(to: id, by: proxy)
                } else {
                    places.go(to: FollowingScroll.top, by: proxy)
                }
            }
        }
    }

    /// The id of a scroll's top, gone to when a new tree is drawn with no fragment.
    public static var top: String { "moldable-top" }
}

/// How a frame's tree is divided for drawing: its aside (the sidebar), what is
/// complementary to the page (the inspector), and the rest.
public enum FrameParts {
    /// The components a frame is made of (co.fwoar.moldable.ui: "a frame's parts").
    static let tags: Set<String> = ["sidebar", "main", "rail", "place"]

    /// Whether a part is not drawn here: a place for data (the browser's), or a hidden
    /// place nothing was put in.
    static func isUndrawn(_ pane: JSON) -> Bool {
        guard pane.tag == "place" else { return false }
        let props = pane.props
        return props["role"]?.string == "data" || (props["hidden"]?.bool == true && pane["placed"] == nil)
    }

    /// A sidebar's parts, the frame's own parts opened: what is a row (or sections) of a
    /// sidebar. An empty place and one not drawn are left out.
    static func flattened(_ pane: JSON) -> [JSON] {
        guard tags.contains(pane.tag) else { return [pane] }
        if isUndrawn(pane) { return [] }
        return pane.children.flatMap(flattened)
    }

    /// Whether a pane is complementary to what it is beside: the frame's rail.
    static func isComplementary(_ pane: JSON) -> Bool { pane.tag == "rail" }

    /// The frame's main part split into what is complementary to it (drawn beside it, as
    /// the window's inspector) and the rest; nil where nothing in it is complementary or
    /// what is has nothing placed in it.
    static func complementary(_ rest: JSON) -> (side: JSON?, rest: JSON) {
        var side: JSON?
        func strip(_ pane: JSON) -> JSON {
            guard side == nil, case .object(var o) = pane else { return pane }
            var kept: [JSON] = []
            for child in pane.children {
                if side == nil, isComplementary(child) {
                    side = child
                } else {
                    kept.append(strip(child))
                }
            }
            if o["children"] != nil { o["children"] = .array(kept) }
            return .object(o)
        }
        let stripped = strip(rest)
        guard let found = side, found.children.contains(where: { $0["placed"] != nil }) else { return (nil, rest) }
        return (found, stripped)
    }

    /// The frame's root with the UI placed, split into its aside (if any) and the rest.
    static func parts(_ root: JSON) -> (aside: JSON?, rest: JSON) {
        guard case .object(var o) = root else { return (nil, root) }
        let children = root.children
        guard let at = children.firstIndex(where: { $0.tag == "sidebar" }) else {
            return (nil, root)
        }
        var rest = children
        let aside = rest.remove(at: at)
        o["children"] = .array(rest)
        return (aside, .object(o))
    }

    /// Top-level `:links` entries declared in a frame's sidebar.
    public static func links(in root: JSON?) -> [(label: String, href: String)] {
        guard let root, let aside = parts(root).aside else { return [] }
        return flattened(aside)
            .filter { $0.tag == "links" }
            .flatMap { pane in
                (pane.props["items"]?.array ?? []).compactMap { item in
                    guard let label = item[0]?.string, let href = item[1]?.string else { return nil }
                    return (label: label, href: href)
                }
            }
    }

    /// The sidebar's item for what is shown (`Session.marked`): the one the live source it
    /// follows names — the router's `:current`, by a link's key or a page's ref.
    @MainActor static func shownAddress(in aside: JSON?, session: Session, manager: FrameManager) -> String? {
        guard let aside else { return nil }
        let items = flattened(aside).flatMap { manager.sidebar(for: $0) ?? [] }.flatMap(\.items)
        return session.marked(among: items.map { ($0.key, $0.follows) }).map { items[$0].address }
    }
}

/// The session's UI drawn inside the session's frame (`Session.frameTree`): the
/// frame's aside in the platform's native sidebar (`UISplitViewController` on iOS/iPadOS,
/// `NSSplitViewController` on macOS), the rest — the UI in its places — beside it.
///
/// The session is the sole source of navigation state: on a compact phone the split view
/// opens on the page, its sidebar one step back in UIKit's navigation stack, and advances
/// to the page again only when `Session.navigation` increments.
public struct FramedView: View {
    let session: Session
    let manager: FrameManager
    let otherwise: String?
    let title: String
    let subtitle: String
    let bar: @MainActor (Bool) -> [BarItem]

    @MainActor public init(
        session: Session,
        manager: FrameManager,
        otherwise: String? = nil,
        title: String = "",
        subtitle: String = "",
        bar: @escaping @MainActor (Bool) -> [BarItem] = { _ in [] }
    ) {
        self.session = session
        self.manager = manager
        self.otherwise = otherwise
        self.title = title
        self.subtitle = subtitle
        self.bar = bar
    }

    public var body: some View {
        let framed = session.frameTree?.placing(session.tree, otherwise: otherwise)
        let (aside, whole) = framed.map(FrameParts.parts) ?? (nil, session.tree?.root ?? .null)
        let (side, rest) = framed != nil ? FrameParts.complementary(whole) : (nil, whole)
        let hasContent = framed != nil || session.tree?.root != nil
        let extracted = aside.map { ExtractedSidebar.extract(from: $0, manager: manager) }
        let shown = FrameParts.shownAddress(in: aside, session: session, manager: manager)
        let session = self.session
        let detail = AnyView(
            PageMainColumn(session: session, manager: manager, rest: rest, hasContent: hasContent)
                .inputContext(session, manager: manager)
        )
        let config = ShellConfiguration(
            session: session,
            manager: manager,
            title: title,
            subtitle: subtitle,
            sidebarTitle: extracted?.title,
            sidebarSearch: extracted?.search,
            sidebar: extracted?.blocks,
            shown: shown,
            navigation: session.navigation,
            startsOnDetail: true,
            side: side,
            pick: { address in Task { _ = await session.follow(address) } },
            bar: bar,
            detail: detail
        )
        NativeShellHost(config: config)
            .shellSafeArea()
            // the menu bar's commands (`MoldableCommands`) run in the window in front
            .focusedSceneValue(\.moldableSession, session)
    }
}

/// The main column of a framed UI: its scrollable body, problems, and notice bar.
private struct PageMainColumn: View {
    let session: Session
    let manager: FrameManager
    let rest: JSON
    let hasContent: Bool
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var horizontalMargin: CGFloat { sizeClass == .compact ? 16 : 24 }
    #else
    private let horizontalMargin: CGFloat = 28
    #endif

    var body: some View {
        let ctx = PaneContext(session: session, manager: manager)
        VStack(spacing: 0) {
            FollowingScroll(session: session) {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear.frame(height: 0).id(FollowingScroll<EmptyView>.top)
                    if let tree = session.tree, !tree.problems.isEmpty {
                        ProblemsList(problems: tree.problems)
                    }
                    if hasContent {
                        ctx.draw(rest).environment(\.proseIsShown, true)
                    } else if session.loading {
                        ProgressView()
                    }
                }
                .padding(.horizontal, horizontalMargin)
                .padding(.vertical, 20)
                // the whole width: a measure, where one is wanted, is the document's or its
                // components' (prose keeps its own), never the frame's
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .loadingVeil(session, hasContent: hasContent)
            if let changed = session.changed { ChangedBar(session: session, changed: changed) }
            if let note = session.outboxNote { OutboxBar(session: session, note: note) }
            if let notice = session.notice { NoticeBar(notice: notice, retry: session.retry) }
        }
    }
}

/// What is shown has changed underneath it, and is kept (facts#8d71877c): said quietly
/// under it, in the flow and over nothing, beside a gadget naming the command that shows
/// it as it now is (the core's words and command: `Session.changed`). Nothing is drawn
/// again until it is run, so what is being typed or has been selected stays.
struct ChangedBar: View {
    let session: Session
    let changed: Changed
    var body: some View {
        Divider()
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(changed.text, systemImage: "arrow.clockwise")
                .labelStyle(.titleAndIcon)
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(changed.label) { Task { await session.run(.array([.string(changed.command)])) } }
                .font(.footnote)
                .buttonStyle(.borderless)
                .fingerSized()
                .accessibilityHint("Shows this page as it now is")
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}

/// What waits to be sent, or was not taken by the server, said as `ChangedBar` says its own:
/// the core's words, beside a gadget for the command that shows it (`Session.outboxNote`).
struct OutboxBar: View {
    let session: Session
    let note: JSON
    var body: some View {
        Divider()
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(note["text"]?.string ?? "", systemImage: "arrow.up.circle")
                .labelStyle(.titleAndIcon)
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let command = note["command"] {
                Button(note["label"]?.string ?? "Show") { Task { await session.run(command) } }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                    .fingerSized()
                    .accessibilityHint("Shows the changes made on this device")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}

/// The discreet mark on what shows an object a change to which waits to be sent (a pane the
/// core says is "unsent"): in its corner, over nothing that is pressed.
struct Unsent: ViewModifier {
    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            Image(systemName: "arrow.up.circle")
                .font(.caption2).foregroundStyle(.secondary)
                .allowsHitTesting(false)
                .accessibilityLabel("Not sent yet")
        }
    }
}

/// What the session could not do, said under what is shown; where it was a drawing
/// that failed, with a way to try again.
struct NoticeBar: View {
    let notice: String
    let retry: (@MainActor () async -> Void)?
    var body: some View {
        Divider()
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(notice).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let retry {
                Button("Retry") { Task { await retry() } }
                    .font(.callout)
                    .fingerSized()
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}

/// A document's problems, listed.
struct ProblemsList: View {
    let problems: [JSON]
    var body: some View {
        VStack(alignment: .leading) {
            Text("This UI document has problems:").bold()
            ForEach(Array(problems.enumerated()), id: \.offset) { _, p in
                Text("\(p["path"]?.array?.map(\.text).joined(separator: " ") ?? "") — \(p["message"]?.text ?? "")")
                    .font(.callout.monospaced())
            }
        }
        .foregroundStyle(.red)
    }
}

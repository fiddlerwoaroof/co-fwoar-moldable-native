import MoldableCore
import SwiftUI

// A frame drawn natively: the application's frame document (the wiki's shell) made of
// plain elements (`el`), with the UI shown placed in its places (PaneTree.placing). Its
// aside, where it has one, is drawn by the platform's own sidebar controller beside the
// main column (`UIKitShell` on iOS/iPadOS, `AppKitShell` on macOS).

extension FrameManager {
    func registerFramePanes() {
        register("el") { p, c in AnyView(ElementPane(pane: p, ctx: c)) }
        register("links") { p, c in AnyView(LinksPane(pane: p, ctx: c)) }
        registerSidebar("links") { pane in
            let items: [SidebarItem] = (pane.props["items"]?.array ?? []).compactMap { item in
                guard let label = item[0]?.string, let address = item[1]?.string else { return nil }
                return SidebarItem(
                    title: AttributedString(label),
                    address: address,
                    alternates: address == "/index" ? ["/"] : []
                )
            }
            return items.isEmpty ? [] : [SidebarSection(title: "", items: items)]
        }
    }
}

/// A plain element: its text, then its children, one under another. A script holds
/// data for the browser, and a hidden element waits for a script to show it: neither
/// is drawn — unless a region was placed in it, which is what would have shown it.
struct ElementPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        let props = pane.props
        let hidden = props["hidden"]?.bool == true && pane["placed"] == nil
        let text = props["text"]?.string
        if props["tag"]?.string == "script" || hidden || (pane.children.isEmpty && text == nil) {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if let text { Text(text) }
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
    var body: some View {
        let items: [(label: String, address: String)] = (pane.props["items"]?.array ?? []).compactMap { item in
            guard let label = item[0]?.string, let address = item[1]?.string else { return nil }
            return (label, address)
        }
        let links = ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            Button {
                Task { _ = await ctx.session.follow(item.address) }
            } label: {
                Text(item.label).foregroundStyle(.tint).padding(.vertical, 2).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fingerSized(alignment: .leading)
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
    /// Where it goes: the item is chosen while the session shows this address (or one of
    /// `alternates`, such as `"/"` for `"/index"`).
    public var address: String
    public var alternates: [String]

    public init(
        title: AttributedString,
        subtitle: String? = nil,
        systemImage: String? = nil,
        address: String,
        alternates: [String] = []
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.address = address
        self.alternates = alternates
    }

    public func matches(_ shownPath: String) -> Bool {
        address == shownPath || alternates.contains(shownPath)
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

    public init(session: Session, @ViewBuilder content: () -> Content) {
        self.session = session
        self.content = content()
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content.environment(\.revealInPage) { id in
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { proxy.scrollTo(id, anchor: .top) }
                }
            }
            .onChange(of: session.pointings) { _, _ in
                if let id = session.fragment { withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id, anchor: .top) } }
            }
            .onChange(of: session.tree) { _, _ in
                if let id = session.fragment {
                    proxy.scrollTo(id, anchor: .top)
                } else {
                    proxy.scrollTo(FollowingScroll.top, anchor: .top)
                }
            }
        }
    }

    /// The id of a scroll's top, gone to when a new tree is drawn with no fragment.
    public static var top: String { "moldable-top" }
}

/// How a frame's tree is divided for drawing: its aside (the sidebar), what is
/// complementary to the page (the inspector), and the rest.
enum FrameParts {
    /// An aside's parts, its plain elements opened: what is a row (or sections) of a
    /// sidebar. A hidden element and a script are left out.
    static func flattened(_ pane: JSON) -> [JSON] {
        guard pane.tag == "el" else { return [pane] }
        let props = pane.props
        if props["tag"]?.string == "script" || (props["hidden"]?.bool == true && pane["placed"] == nil) { return [] }
        return pane.children.flatMap(flattened)
    }

    /// Whether a pane is complementary to what it is beside (an element whose role says
    /// so: ARIA's `complementary`, the browser's rail) and holds something placed.
    static func isComplementary(_ pane: JSON) -> Bool {
        pane.tag == "el" && pane.props["attrs"]?["role"]?.string == "complementary"
    }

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
        guard let at = children.firstIndex(where: { $0.tag == "el" && $0.props["tag"]?.string == "aside" }) else {
            return (nil, root)
        }
        var rest = children
        let aside = rest.remove(at: at)
        o["children"] = .array(rest)
        return (aside, .object(o))
    }

    /// The sidebar's item for what is shown: the one whose address is the session's path
    /// (a fragment is a place on the page).
    @MainActor static func shownAddress(in aside: JSON?, session: Session, manager: FrameManager) -> String? {
        guard let aside,
            let shown = session.address?.split(separator: "#", maxSplits: 1).first.map(String.init)
        else { return nil }
        for part in flattened(aside) {
            for section in manager.sidebar(for: part) ?? [] {
                if let item = section.items.first(where: { $0.matches(shown) }) { return item.address }
            }
        }
        return nil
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
    @State private var wholeWidth = false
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
                // a page's measure, unless what is drawn wants the whole width (a column browser)
                .frame(maxWidth: wholeWidth ? .infinity : 840, alignment: .leading)
                .frame(maxWidth: .infinity)
                .onPreferenceChange(WantsWholeWidth.self) { wholeWidth = $0 }
            }
            if let notice = session.notice { NoticeBar(notice: notice, retry: session.retry) }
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

import MoldableCore
import SwiftUI

// A frame drawn natively: the application's frame document (the wiki's shell) made of
// plain elements (`el`), with the UI shown placed in its places (PaneTree.placing). Its
// aside, where it has one, is a sidebar beside the rest — as a page's frame lays an
// aside beside a main column.

extension FrameManager {
    func registerFramePanes() {
        register("el") { p, c in AnyView(ElementPane(pane: p, ctx: c)) }
        register("links") { p, c in AnyView(LinksPane(pane: p, ctx: c)) }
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
public struct SidebarSection: Sendable {
    public var title: String
    public var items: [SidebarItem]
    public init(title: String, items: [SidebarItem]) {
        self.title = title
        self.items = items
    }
}

public struct SidebarItem: Sendable {
    public var title: AttributedString
    /// Where it goes: the item is chosen while the session shows this address.
    public var address: String
    public init(title: AttributedString, address: String) {
        self.title = title
        self.address = address
    }
}

/// A pane's sections in a sidebar: the platform's own collapsible sections, a row
/// for each item, tagged with its address for the list's selection — or, where the list
/// has no selection (a phone's: there a selection is a navigation of the split view's
/// own), a button that follows it (`pick`). Sections and rows
/// are identified by what they are (a title, an address), never by position: the
/// list's outline keeps its rows by those ids, and offsets repeated at every level
/// (a section 0, a row 0 in each) left it toggling no section, or the wrong one.
struct SidebarSections: View {
    let sections: [SidebarSection]
    /// The sections closed, by title (all are open until one is closed). Each section's
    /// binding is derived from this one, so a click on the system's own toggle redraws
    /// the list: a Binding(get:set:) made by hand reads the state only in its closure,
    /// outside any body, and SwiftUI never sees that the list depends on it.
    @Binding var closed: Set<String>
    var pick: ((String) -> Void)?

    var body: some View {
        ForEach(sections, id: \.title) { section in
            Section(isExpanded: $closed[open: section.title]) {
                ForEach(section.items, id: \.address) { item in
                    if let pick {
                        Button {
                            pick(item.address)
                        } label: {
                            Text(item.title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
                    } else {
                        Text(item.title).lineLimit(2).tag(item.address)
                    }
                }
            } header: {
                Text(section.title)
            }
        }
    }
}

extension Set where Element == String {
    /// Whether a section is open: not among those closed (a settable key path, so a
    /// binding to it is derived from the set's).
    fileprivate subscript(open title: String) -> Bool {
        get { !contains(title) }
        set { if newValue { remove(title) } else { insert(title) } }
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
}

/// The session's UI drawn inside the session's frame (`Session.frameTree`): the
/// frame's aside as a sidebar, the rest — the UI in its places — beside it. Regions
/// with no place follow; a UI with no regions fills the place `otherwise` names.
///
/// The application's title and toolbar (`bar`) are given here, not put around it: the
/// platform shows a title and toolbar only from inside the navigation container this
/// makes (the split view's detail, or a stack where the frame has no aside). In a
/// compact width (a phone) the split view opens on what is shown, the sidebar a step
/// back, and choosing in the sidebar goes to what was chosen.
public struct FramedView<Bar: ToolbarContent>: View {
    let session: Session
    let manager: FrameManager
    let otherwise: String?
    let title: String
    let bar: Bar
    /// The row shown as chosen (where the list has a selection: not on a phone).
    @State private var chosen: String?
    /// The row the frame itself last marked chosen (to follow the address shown): its
    /// change is not a choice, and follows nothing.
    @State private var marked: String?
    /// The sidebar's sections closed, by title.
    @State private var closed: Set<String> = []
    /// Whether what is complementary to the page (the browser's rail) is shown beside it,
    /// once chosen: until then, where there is room for it (never over the page on a phone).
    @State private var sideChosen: Bool?
    /// The column a compact split view shows — on a phone, what is visible. One thing
    /// moves it to the page: a navigation beginning (`Session.navigation`, watched where
    /// it is always drawn), whatever began it (a row of the sidebar, a link, back or
    /// forward). One thing moves it to the
    /// sidebar: the reader, by the split view's back button. Nothing else — not a redraw,
    /// not the address, not the list's selection — so the sidebar stays shown until the
    /// reader leaves it.
    @State private var column = NavigationSplitViewColumn.detail
    /// Whether what is shown wants the whole width of the window (`WantsWholeWidth`).
    @State private var wholeWidth = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    @MainActor public init(
        session: Session, manager: FrameManager, otherwise: String? = nil, title: String = "",
        @ToolbarContentBuilder bar: () -> Bar
    ) {
        self.init(session: session, manager: manager, otherwise: otherwise, title: title, toolbar: bar())
    }

    @MainActor init(session: Session, manager: FrameManager, otherwise: String?, title: String, toolbar: Bar) {
        self.session = session
        self.manager = manager
        self.otherwise = otherwise
        self.title = title
        self.bar = toolbar
    }

    /// Whether the width is a phone's (the size class iOS gives a compact window).
    var compact: Bool { sizeClass == .compact }

    var sideShown: Binding<Bool> {
        Binding(get: { sideChosen ?? !compact }, set: { sideChosen = $0 })
    }

    /// The row shown as chosen, as the frame marks it (not as the reader picks it): where
    /// there is room for a selection to be only a mark. On a phone a list's selection is
    /// the split view's navigation, so the frame sets none there.
    private func mark(_ address: String?) {
        guard !compact, chosen != address else { return }
        marked = address
        chosen = address
    }

    /// The sidebar's item for what is shown: the one whose address is the address the
    /// session shows (its path: a fragment is a place on the page). What is shown is the
    /// session's address, as the browser's is its location — never guessed from a UI's
    /// state.
    func shownAddress(_ aside: JSON) -> String? {
        guard let shown = session.address?.split(separator: "#", maxSplits: 1).first.map(String.init) else { return nil }
        for part in FrameParts.flattened(aside) {
            for section in manager.sidebar(for: part) ?? [] {
                if let item = section.items.first(where: { $0.address == shown }) { return item.address }
            }
        }
        return nil
    }

    public var body: some View {
        let ctx = PaneContext(session: session, manager: manager)
        let framed = session.frameTree?.placing(session.tree, otherwise: otherwise)
        let (aside, whole) = framed.map(FrameParts.parts) ?? (nil, .null)
        let (side, rest) = FrameParts.complementary(whole)
        let main = VStack(spacing: 0) {
            FollowingScroll(session: session) {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear.frame(height: 0).id(FollowingScroll<EmptyView>.top)
                    if let tree = session.tree, !tree.problems.isEmpty {
                        ProblemsList(problems: tree.problems)
                    }
                    if framed != nil { ctx.draw(rest).environment(\.proseIsShown, true) } else if session.loading { ProgressView() }
                }
                .padding(20)
                // a page's measure, unless what is drawn wants the whole width (a column browser)
                .frame(maxWidth: wholeWidth ? .infinity : 900, alignment: .leading)
                .frame(maxWidth: .infinity)
                .onPreferenceChange(WantsWholeWidth.self) { wholeWidth = $0 }
            }
            if let notice = session.notice { NoticeBar(notice: notice, retry: session.retry) }
        }
        .inputContext(session, manager: manager)
        // the menu bar's commands (`MoldableCommands`) run in the window in front
        .focusedSceneValue(\.moldableSession, session)
        // what is complementary to the page (its contents, its notes' index) beside it, as
        // the window's inspector, shown or hidden from the toolbar; on a phone a sheet
        // (a sheet of its own on a phone: an inspector's title and toolbar there are taken
        // for the page's, even while it is hidden)
        .inspector(isPresented: side == nil || compact ? .constant(false) : sideShown) {
            if let side, !compact { SideSheet(compact: false, shown: sideShown) { ctx.draw(side) } }
        }
        .sheet(isPresented: side != nil && compact ? sideShown : .constant(false)) {
            if let side { SideSheet(compact: true, shown: sideShown) { ctx.draw(side) } }
        }
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            bar
            if side != nil {
                ToolbarItem(placement: sidePlacement) {
                    Button {
                        sideShown.wrappedValue.toggle()
                    } label: {
                        Label("On this page", systemImage: "sidebar.right")
                    }
                    .help(sideShown.wrappedValue ? "Hide what is on this page" : "Show what is on this page")
                }
            }
        }
        if let aside {
            NavigationSplitView(preferredCompactColumn: $column) {
                // the platform's own sidebar, a row for each part of the aside: it keeps
                // what is drawn and what is clicked together under the window's toolbar,
                // where a scroll view of our own drew its rows lower than it hit them
                List(selection: compact ? .constant(nil) : $chosen) {
                    ForEach(Array(FrameParts.flattened(aside).enumerated()), id: \.offset) { _, part in
                        if let sections = manager.sidebar(for: part) {
                            // a pane that is sections of links: the sidebar's own sections
                            // (on a phone, buttons: a navigation, which shows the page)
                            SidebarSections(
                                sections: sections, closed: $closed,
                                pick: compact ? { address in Task { _ = await session.follow(address) } } : nil)
                        } else {
                            ctx.draw(part).listRowSeparator(.hidden).selectionDisabled()
                        }
                    }
                }
                .listStyle(.sidebar)
                // where there is room, the row chosen is the UI shown (however it was
                // reached), and choosing another follows its address
                .onChange(of: session.address) { _, _ in mark(shownAddress(aside)) }
                .onAppear { mark(shownAddress(aside)) }
                // an iPad's window grown from compact: the row shown is marked again
                .onChange(of: compact) { _, _ in mark(shownAddress(aside)) }
                .onChange(of: chosen) { _, address in
                    // the frame's own mark is not a choice
                    if address == marked {
                        marked = nil
                        return
                    }
                    marked = nil
                    guard let address, address != shownAddress(aside) else { return }
                    Task { _ = await session.follow(address) }
                }
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 400)
            } detail: {
                main
            }
            // on a phone, where the reader went is what is shown — watched by the split
            // view, which is always drawn: on the sidebar column, hidden while the page is
            // shown, a navigation made from the page went unseen until the sidebar came
            // back, and then, seen late, sent the reader straight back to the page
            .onChange(of: session.navigation) { _, _ in column = .detail }
        } else {
            NavigationStack { main }
        }
    }

    /// Where the button for what is on this page goes: beside the page's own actions, or —
    /// on a phone, whose top bar has room for few — in the bottom bar.
    var sidePlacement: ToolbarItemPlacement {
        #if os(iOS)
        compact ? .bottomBar : .primaryAction
        #else
        .primaryAction
        #endif
    }
}

extension FramedView where Bar == ToolbarItemGroup<EmptyView> {
    /// The frame with no toolbar of the application's own.
    @MainActor public init(session: Session, manager: FrameManager, otherwise: String? = nil, title: String = "") {
        self.init(session: session, manager: manager, otherwise: otherwise, title: title, toolbar: ToolbarItemGroup { EmptyView() })
    }
}

/// What is complementary to the page, in the window's inspector: a column beside it, or on
/// a phone a sheet, which opens half way and closes with Done.
struct SideSheet<Content: View>: View {
    let compact: Bool
    @Binding var shown: Bool
    @ViewBuilder var content: Content

    var body: some View {
        let scroll = ScrollView {
            VStack(alignment: .leading, spacing: 18) { content }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if compact {
            NavigationStack {
                scroll
                    .navigationTitle("On this page")
                    #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { shown = false } }
                    }
            }
            .presentationDetents([.medium, .large])
        } else {
            scroll.inspectorColumnWidth(min: 200, ideal: 260, max: 360)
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

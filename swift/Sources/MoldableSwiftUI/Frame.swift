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
            .fingerSized()
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { links }
            VStack(alignment: .leading, spacing: 6) { links }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
/// for each item, tagged with its address for the list's selection. Sections and rows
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

    var body: some View {
        ForEach(sections, id: \.title) { section in
            Section(isExpanded: $closed[open: section.title]) {
                ForEach(section.items, id: \.address) { item in
                    Text(item.title).lineLimit(2).tag(item.address)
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
public struct FollowingScroll<Content: View>: View {
    let session: Session
    let content: Content

    public init(session: Session, @ViewBuilder content: () -> Content) {
        self.session = session
        self.content = content()
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView { content }
                .onChange(of: session.pointings) { _, _ in
                    if let id = session.fragment { withAnimation { proxy.scrollTo(id, anchor: .top) } }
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

/// The session's UI drawn inside the session's frame (`Session.frameTree`): the
/// frame's aside as a sidebar, the rest — the UI in its places — beside it. Regions
/// with no place follow; a UI with no regions fills the place `otherwise` names.
public struct FramedView: View {
    let session: Session
    let manager: FrameManager
    let otherwise: String?
    @State private var chosen: String?
    /// The sidebar's sections closed, by title.
    @State private var closed: Set<String> = []
    /// Whether what is complementary to the page (the browser's rail) is shown beside it.
    @State private var sideShown = true

    @MainActor public init(session: Session, manager: FrameManager, otherwise: String? = nil) {
        self.session = session
        self.manager = manager
        self.otherwise = otherwise
    }

    /// An aside's parts, its plain elements opened: what is a row (or sections) of a
    /// sidebar. A hidden element and a script are left out.
    static func flattened(_ pane: JSON) -> [JSON] {
        guard pane.tag == "el" else { return [pane] }
        let props = pane.props
        if props["tag"]?.string == "script" || (props["hidden"]?.bool == true && pane["placed"] == nil) { return [] }
        return pane.children.flatMap(flattened)
    }

    /// The sidebar's item for what is shown: the one whose address is the address the
    /// session shows (its path: a fragment is a place on the page). What is shown is the
    /// session's address, as the browser's is its location — never guessed from a UI's
    /// state.
    func shownAddress(_ aside: JSON) -> String? {
        guard let shown = session.address?.split(separator: "#", maxSplits: 1).first.map(String.init) else { return nil }
        for part in FramedView.flattened(aside) {
            for section in manager.sidebar(for: part) ?? [] {
                if let item = section.items.first(where: { $0.address == shown }) { return item.address }
            }
        }
        return nil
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

    public var body: some View {
        let ctx = PaneContext(session: session, manager: manager)
        let framed = session.frameTree?.placing(session.tree, otherwise: otherwise)
        let (aside, whole) = framed.map(FramedView.parts) ?? (nil, .null)
        let (side, rest) = FramedView.complementary(whole)
        let main = VStack(spacing: 0) {
            FollowingScroll(session: session) {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear.frame(height: 0).id(FollowingScroll<EmptyView>.top)
                    if let tree = session.tree, !tree.problems.isEmpty {
                        ProblemsList(problems: tree.problems)
                    }
                    if framed != nil { ctx.draw(rest) } else if session.loading { ProgressView() }
                }
                .padding(20)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            if let notice = session.notice {
                Divider()
                Text(notice).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            }
        }
        .inputContext(session, manager: manager)
        // what is complementary to the page (its contents, its notes' index) beside it, as
        // the window's inspector, shown or hidden from the toolbar
        .inspector(isPresented: side == nil ? .constant(false) : $sideShown) {
            if let side {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) { ctx.draw(side) }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .inspectorColumnWidth(min: 200, ideal: 260, max: 360)
            }
        }
        .toolbar {
            if side != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        sideShown.toggle()
                    } label: {
                        Label("On this page", systemImage: "sidebar.right")
                    }
                    .help(sideShown ? "Hide what is on this page" : "Show what is on this page")
                }
            }
        }
        if let aside {
            NavigationSplitView {
                // the platform's own sidebar, a row for each part of the aside: it keeps
                // what is drawn and what is clicked together under the window's toolbar,
                // where a scroll view of our own drew its rows lower than it hit them
                List(selection: $chosen) {
                    ForEach(Array(FramedView.flattened(aside).enumerated()), id: \.offset) { _, part in
                        if let sections = manager.sidebar(for: part) {
                            // a pane that is sections of links: the sidebar's own sections
                            SidebarSections(sections: sections, closed: $closed)
                        } else {
                            ctx.draw(part).listRowSeparator(.hidden).selectionDisabled()
                        }
                    }
                }
                .listStyle(.sidebar)
                // the row chosen is the UI shown (however it was reached); choosing
                // another follows its address
                .onChange(of: session.address) { _, _ in chosen = shownAddress(aside) }
                .onAppear { chosen = shownAddress(aside) }
                .onChange(of: chosen) { _, address in
                    if let address, address != shownAddress(aside) { Task { _ = await session.follow(address) } }
                }
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 400)
            } detail: {
                main
            }
        } else {
            main
        }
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

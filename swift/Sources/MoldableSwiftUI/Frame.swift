import SwiftUI
import MoldableCore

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
            Button { Task { _ = await ctx.session.follow(item.address) } } label: {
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
                .onChange(of: session.fragment) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .top) } } }
                .onChange(of: session.tree) { _, _ in
                    if let id = session.fragment { proxy.scrollTo(id, anchor: .top) } else { proxy.scrollTo(FollowingScroll.top, anchor: .top) }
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

    @MainActor public init(session: Session, manager: FrameManager, otherwise: String? = nil) {
        self.session = session
        self.manager = manager
        self.otherwise = otherwise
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
        let (aside, rest) = framed.map(FramedView.parts) ?? (nil, .null)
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
        if let aside {
            NavigationSplitView {
                // the platform's own sidebar, a row for each part of the aside: it keeps
                // what is drawn and what is clicked together under the window's toolbar,
                // where a scroll view of our own drew its rows lower than it hit them
                List {
                    ForEach(Array(aside.children.enumerated()), id: \.offset) { _, part in
                        ctx.draw(part).listRowSeparator(.hidden)
                    }
                }
                .listStyle(.sidebar)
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

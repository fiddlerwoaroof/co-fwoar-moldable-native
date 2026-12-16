import MoldableCore
import SwiftUI

// The framework's components as SwiftUI views: what each abstract pane carries
// (co.fwoar.moldable.ui's :pane functions) drawn with the platform's own controls.

extension FrameManager {
    func registerStandardPanes() {
        // containers
        register("stack") { p, c in AnyView(StackPane(pane: p, ctx: c)) }
        register("region") { p, c in AnyView(StackPane(pane: p, ctx: c)) }
        register("row") { p, c in AnyView(RowPane(pane: p, ctx: c)) }
        register("measure") { p, c in AnyView(MeasurePane(pane: p, ctx: c)) }
        register("markdown") { p, c in AnyView(MarkdownPane(pane: p, ctx: c)) }
        register("section") { p, c in AnyView(SectionPane(pane: p, ctx: c)) }
        register("dialog") { p, c in AnyView(DialogPane(pane: p, ctx: c)) }
        register("import") { p, c in AnyView(ImportPane(pane: p, ctx: c)) }
        register("grid") { p, c in AnyView(GadgetView(p["gadget"] ?? .null, ctx: c)) }
        register("edit") { p, c in AnyView(EditPane(pane: p, ctx: c)) }
        register("acceptor") { p, c in AnyView(AcceptorPane(pane: p, ctx: c)) }
        register("files") { p, c in AnyView(GadgetView(p["gadget"] ?? .null, ctx: c)) }
        // text
        register("heading") { p, _ in AnyView(HeadingPane(pane: p)) }
        register("text") { p, _ in
            // a paragraph per string, as the web draws it
            AnyView(
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array((p["text"]?.array ?? []).enumerated()), id: \.offset) { _, s in
                        Text(s.text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                })
        }
        register("label") { p, _ in
            AnyView(
                Text(p["text"]?.array?.map(\.text).joined(separator: " ") ?? "")
                    .font(.footnote)
                    .foregroundStyle(.secondary))
        }
        // views: one panel anatomy
        register("table") { p, c in AnyView(ViewFigure(pane: p, ctx: c) { TablePane(pane: p, ctx: c) }) }
        register("list") { p, c in AnyView(ViewFigure(pane: p, ctx: c) { ListPane(pane: p, ctx: c) }) }
        register("stat") { p, c in AnyView(ViewFigure(pane: p, ctx: c) { StatPane(pane: p) }) }
        register("choose") { p, c in
            // a control: its label says what it is (a source's name is no heading)
            // drawn as a control, not a panel: its label says what it is (a source's name is no
            // heading, its query nothing a chooser reads) — a titled one is a panel
            if p["title"] != nil {
                return AnyView(ViewFigure(pane: p, ctx: c) { GadgetView(p["gadget"] ?? .null, label: p["label"]?.string, ctx: c) })
            }
            if let error = p["error"]?.string { return AnyView(Text(error).foregroundStyle(.red).font(.callout.monospaced())) }
            return AnyView(
                VStack(alignment: .leading, spacing: 4) {
                    if let label = p["label"]?.string { Text(label).font(.callout).foregroundStyle(.secondary) }
                    GadgetView(p["gadget"] ?? .null, ctx: c)
                })
        }
        register("tree") { p, c in AnyView(ViewFigure(pane: p, ctx: c) { TreePane(pane: p, ctx: c) }) }
        register("graph") { p, c in AnyView(ViewFigure(pane: p, ctx: c) { GraphPane(pane: p, ctx: c) }) }
        register("timeline") { p, c in AnyView(ViewFigure(pane: p, ctx: c) { TimelinePane(pane: p, ctx: c) }) }
        // the graph edited, and a query written and run
        register("schema") { p, c in AnyView(EditTablePane(pane: p, ctx: c)) }
        register("facts-of") { p, c in AnyView(EditTablePane(pane: p, ctx: c)) }
        register("query") { p, c in AnyView(QueryPane(pane: p, ctx: c)) }
        // controls
        register("value") { p, c in AnyView(ValuePane(pane: p, ctx: c)) }
        register("button") { p, c in AnyView(GadgetView(p["gadget"] ?? .null, ctx: c)) }
        // the moves an object may make from where it stands: a button each, side by side
        register("moves") { p, c in AnyView(MovesPane(pane: p, ctx: c)) }
        register("input") { p, c in AnyView(GadgetView(p["gadget"] ?? .null, label: p["label"]?.string, ctx: c)) }
        // what a view that :accepts a command asks with: gadgets holding their values
        register("field") { p, c in AnyView(GadgetView(p["gadget"] ?? .null, label: p["label"]?.string, ctx: c)) }
        register("menu") { p, c in AnyView(GadgetView(p["gadget"] ?? .null, label: p["label"]?.string, ctx: c)) }
        register("inspector") { p, c in AnyView(InspectorPane(pane: p, ctx: c)) }
        register("columns") { p, c in AnyView(ColumnsPane(pane: p, ctx: c)) }
        registerFramePanes()
        registerLayoutPanes()
    }
}

// MARK: containers

/// Its children no wider than the width the document gives (a page's measure), and
/// narrower where the box is: the core gives the length taken apart (`amount`, `unit`);
/// a rem or an em is the body text's size, grown with it.
struct MeasurePane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16
    var body: some View {
        let stack = StackPane(pane: pane, ctx: ctx)
        let amount = pane["amount"]?.string.flatMap { Double($0) }.map { CGFloat($0) }
        switch (amount, pane["unit"]?.string) {
        case (let n?, "%"):
            stack.containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in width * n / 100 }
                .frame(maxWidth: .infinity, alignment: .leading)
        case (let n?, let unit?):
            let points: CGFloat =
                switch unit {
                case "rem", "em": n * em
                case "ch": n * em / 2
                default: n  // px
                }
            stack.frame(maxWidth: points, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            stack
        }
    }
}

/// A row: its children side by side as the core's `row-layout` says — each as wide as
/// what it holds, or sharing the width by `ratio`; where the row names a least width
/// (`min`), children its box has no room for wrap onto further lines (adapting to its
/// box, not the window).
struct RowPane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16

    /// A length of the pane's (`{"amount", "unit"}`) in points; a share of the box (%) has none.
    static func points(_ length: JSON?, em: CGFloat) -> CGFloat? {
        guard let n = length?["amount"]?.string.flatMap({ Double($0) }).map({ CGFloat($0) }) else { return nil }
        switch length?["unit"]?.string {
        case "rem", "em": return n * em
        case "ch": return n * em / 2
        case "px": return n
        default: return nil
        }
    }

    /// The row's layout, from what the pane says of it.
    static func layout(_ pane: JSON, top: Bool, em: CGFloat = 16) -> RatioRow {
        RatioRow(
            weights: pane["ratio"]?.array.map { $0.compactMap(\.number) },
            spacing: points(pane["gap"], em: em) ?? 14, top: top,
            least: points(pane["min"], em: em),
            distribute: pane["distribute"]?.string.flatMap(RatioRow.Distribute.init(rawValue:)) ?? .start)
    }

    var body: some View {
        let row = Self.layout(pane, top: pane["align"]?.string != "stretch", em: em)
        row {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
        }
    }
}

struct SectionPane: View {
    let pane: JSON
    let ctx: PaneContext
    /// The heading's height: every panel's the same, so panels side by side begin together,
    /// and grown with the text size.
    @ScaledMetric(relativeTo: .headline) private var headingHeight: CGFloat = 22
    var body: some View {
        // a titled panel, as the views are (not a GroupBox: its own chrome differs by platform)
        VStack(alignment: .leading, spacing: 8) {
            Text(pane["title"]?.string ?? "").font(.headline).frame(minHeight: headingHeight)
            StackPane(pane: pane, ctx: ctx)
        }
        .padding(10)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
    }
}

struct HeadingPane: View {
    let pane: JSON
    var body: some View {
        let level = Int(pane["level"]?.number ?? 2)
        Text(pane["text"]?.array?.map(\.text).joined(separator: " ") ?? "")
            .font(level <= 2 ? .title2.bold() : level == 3 ? .title3.bold() : .headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: views

/// Every view's panel (the web's `view-figure`): a heading of fixed height saying
/// what the view is of — its title, else its source, and the slots that source
/// reads — a body, and the query line. A source still waiting for a slot, or whose
/// query failed, says so in the body.
struct ViewFigure<Content: View>: View {
    let pane: JSON
    let ctx: PaneContext
    @ViewBuilder let content: () -> Content
    /// The heading's height (as `PanelPane`'s): fixed in proportion, grown with the text.
    @ScaledMetric(relativeTo: .headline) private var headingHeight: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            head
            Group {
                if let waiting = pane["waiting"]?.array {
                    Text("waiting for \(waiting.map(\.text).joined(separator: ", "))").foregroundStyle(.secondary)
                } else if let error = pane["error"]?.string {
                    Text(error).foregroundStyle(.red).font(.callout.monospaced())
                } else {
                    content()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // the query, where there is one (a source still waiting has none yet)
            if let query = pane["source"]?["query"]?.string, !query.isEmpty, query != "nil" {
                Text(query).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail)
                    .textSelection(.enabled)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
    }

    /// Its heading: its title (else its source), and the slots its source reads.
    private var head: some View {
        HStack(spacing: 6) {
            Text(pane["title"]?.string ?? pane["source"]?["name"]?.string ?? pane.tag)
                .font(.headline)
            ForEach(Array((pane["slots"]?.array ?? []).enumerated()), id: \.offset) { _, slot in
                Text("\(slot["slot"]?.string ?? ""): \(slot["title"]?.string ?? slot["value"]?.text ?? "—")")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(.quaternary))
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: headingHeight)
    }
}

/// A tree (rows of [child parent]): each node a presentation, its children under it,
/// shown or hidden with a disclosure; a node met again on its way down is marked.
struct TreePane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        let nodes = pane["nodes"]?.array ?? []
        if nodes.isEmpty {
            Text("no results").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(nodes.enumerated()), id: \.offset) { _, node in TreeNode(node: node, ctx: ctx) }
            }
        }
    }
}

private struct TreeNode: View {
    let node: JSON
    let ctx: PaneContext
    @State private var open = true

    var body: some View {
        let children = node["children"]?.array ?? []
        let item = HStack(spacing: 4) {
            // a node shown by a view of its object, where the tree names one
            if let view = node["pane"] { ctx.draw(view) } else { Cell(cell: node["item"] ?? .null, ctx: ctx) }
            if node["cycle"]?.bool == true { Text("(again)").font(.caption).foregroundStyle(.secondary) }
        }
        if children.isEmpty {
            // under its parent's name, past where a disclosure's chevron would be
            item.padding(.leading, 18).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            DisclosureGroup(isExpanded: $open) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(children.enumerated()), id: \.offset) { _, child in TreeNode(node: child, ctx: ctx) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                item
            }
        }
    }
}

struct ListPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        let items = pane["items"]?.array ?? []
        if items.isEmpty {
            Text("no results").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    // an item shown by a view of its type (the list's :view) is that
                    // view's pane; its note is under it
                    if let view = item["pane"] {
                        VStack(alignment: .leading, spacing: 2) {
                            ctx.draw(view).frame(maxWidth: .infinity, alignment: .leading)
                            if let note = item["note"]?.array {
                                Text(note.map(\.text).joined(separator: " · ")).foregroundStyle(.secondary).font(.callout)
                            }
                        }
                    } else {
                        HStack(spacing: 6) {
                            Cell(cell: item["item"] ?? .null, ctx: ctx)
                            if let note = item["note"]?.array {
                                Text(note.map(\.text).joined(separator: " · ")).foregroundStyle(.secondary).font(.callout)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct StatPane: View {
    let pane: JSON
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(pane["value"].map { $0.isNull ? "—" : $0.text } ?? "—").font(.largeTitle.weight(.semibold).monospacedDigit())
            if let label = pane["label"]?.string { Text(label).foregroundStyle(.secondary) }
        }
    }
}

// MARK: controls

struct ValuePane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        HStack(spacing: 8) {
            if let label = pane["label"]?.string { Text(label).foregroundStyle(.secondary) }
            if let p = pane["presentation"], p.isPresentation {
                PresentationView(p, ctx: ctx)
            } else if let text = pane["text"]?.string, !text.isEmpty {
                Text(text)
            } else {
                Text(pane["empty"]?.string ?? "nothing yet").foregroundStyle(.tertiary)
            }
            if let clear = pane["clear"] {
                DismissGadget(gadget: Gadget(clear), ctx: ctx, symbol: "xmark.circle.fill")
            }
        }
    }
}

/// An object through every view that presents its type: its name and type, a tab for
/// each view (a segmented control), and the view shown — a pane of its own. In a
/// column (`scrolls`) the name and the tabs stay put and the view scrolls under them.
struct InspectedObject: View {
    let inspecting: JSON
    let ctx: PaneContext
    var scrolls = false
    /// What closes it (a card's ✕), drawn beside its name.
    var close: JSON?
    @State private var tab = 0

    var body: some View {
        let views = inspecting["views"]?.array ?? []
        // where the document keeps which view is shown in a slot, a tab is a command
        // and only the view shown has a pane; otherwise the choice is this view's own
        let tabs = (inspecting["tabs"]?.array ?? []).map(Gadget.init)
        let shown = inspecting["shown"]?.number.map { Int($0) }
        let tab = shown ?? self.tab
        let selection = Binding(
            get: { tab },
            set: { at in
                if shown == nil { self.tab = at } else if tabs.indices.contains(at) { ctx.activate(tabs[at]) }
            })
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let object = inspecting["object"], object.isPresentation {
                        PresentationView(object, ctx: ctx).font(.title3.weight(.semibold)).lineLimit(2)
                        if let type = inspecting["type"]?.string, !type.isEmpty {
                            Text(type).font(.caption).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(.quaternary))
                                .fixedSize()
                        }
                    } else {
                        Text("nothing called \(inspecting["ref"]?.string ?? "")").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let close { DismissGadget(gadget: Gadget(close), ctx: ctx, symbol: "xmark.circle.fill").foregroundStyle(.secondary) }
                }
                // the view shown can be molded where it is: the designer over this UI
                // (only for a session that may design: a command not enabled is not offered)
                let design = (views.indices.contains(tab) ? views[tab]["design"].map(Gadget.init) : nil)
                    .flatMap { ctx.enabled($0) ? $0 : nil }
                // … and a new view made of this kind of thing, on this object
                let new = inspecting["new-view"].map(Gadget.init).flatMap { ctx.enabled($0) ? $0 : nil }
                if views.count > 1 || design != nil || new != nil {
                    HStack(spacing: 8) {
                        if views.count > 1 {
                            Picker("View", selection: selection) {
                                ForEach(Array(views.enumerated()), id: \.offset) { i, v in Text(v["title"]?.string ?? "").tag(i) }
                            }
                            .pickerStyle(.segmented).labelsHidden()
                        } else {
                            Spacer(minLength: 0)
                        }
                        if let design {
                            DismissGadget(gadget: design, ctx: ctx, symbol: "pencil").foregroundStyle(.secondary)
                        }
                        if let new {
                            DismissGadget(gadget: new, ctx: ctx, symbol: "plus").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(scrolls ? 12 : 0)
            if scrolls { Divider() }
            if views.indices.contains(tab), let pane = views[tab]["pane"] {
                if scrolls {
                    ScrollView(.vertical) {
                        ctx.draw(pane).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    ctx.draw(pane).padding(.top, 8)
                }
            } else if scrolls {
                Spacer(minLength: 0)
            }
        }
    }
}

struct InspectorPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = pane["title"]?.string {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    if let clear = pane["clear"] { DismissGadget(gadget: Gadget(clear), ctx: ctx) }
                }
            }
            if let inspecting = pane["inspecting"] {
                InspectedObject(inspecting: inspecting, ctx: ctx).id(inspecting["ref"]?.string)
            } else {
                Text(pane["empty"]?.string ?? "").foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
    }
}

/// A drill-down, drawn as a column browser: a column per object on the path, left to
/// right, as tall as the window, each scrolling on its own under its name and tabs; the
/// object opened in the next column shown chosen in this one; what is opened brought
/// into view. Each column is closed with the command it carries (which closes what it
/// led to as well). On a phone a column is the screen's width, and the columns snap.
struct ColumnsPane: View {
    let pane: JSON
    let ctx: PaneContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.revealInPage) private var revealInPage
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    var compact: Bool { sizeClass == .compact }
    #else
    let compact = false
    #endif
    /// A column's width, grown with the text size.
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 340
    /// The column scrolled to (by its place on the path).
    @State private var shown: Int?

    var body: some View {
        let panes = pane["panes"]?.array ?? []
        if panes.isEmpty {
            Text(pane["empty"]?.string ?? "")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
                .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
        } else {
            browser(panes)
        }
    }

    /// The object a column shows.
    private func object(_ p: JSON) -> String? { p["object"]?["object"]?.string ?? p["ref"]?.string }

    /// The context the column at `depth` is drawn in: what is opened from it goes to its
    /// right, and what is open there is shown chosen in it.
    private func column(_ depth: Int, of panes: [JSON]) -> PaneContext {
        var c = ctx
        c.depth = depth
        c.opened = depth + 1 < panes.count ? object(panes[depth + 1]) : nil
        return c
    }

    private func browser(_ panes: [JSON]) -> some View {
        let path = panes.map { object($0) ?? "" }
        return ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(panes.enumerated()), id: \.offset) { i, p in
                    HStack(spacing: 0) {
                        InspectedObject(inspecting: p, ctx: column(i, of: panes), scrolls: true, close: p["close"])
                            .id(object(p))
                            // never wider than the browser: one column at a time where there is room for no more
                            .containerRelativeFrame(.horizontal) { width, _ in compact ? width : min(columnWidth, width) }
                        if i < panes.count - 1 { Divider() }
                    }
                    .id(i)
                }
            }
            .scrollTargetLayout()
        }
        // the newest column in view: on arrival, and whenever the path changes
        .scrollPosition(id: $shown, anchor: .trailing)
        .scrollTargetBehavior(.viewAligned)
        .modifier(OpensAtTrailingEdge())
        .scrollIndicators(.visible)
        .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
        // as tall as the window shows (without taller-than-viewport nesting on landscape phones):
        // the columns scroll, not the page
        .containerRelativeFrame(.vertical) { height, _ in Self.browserHeight(for: height) }
        .id(Self.place)
        // (a turn later: a position set before the columns are laid out is not kept)
        .task {
            shown = panes.count - 1
            frame()
        }
        .onChange(of: path) { _, now in
            withAnimation(reduceMotion ? nil : .snappy) { shown = now.count - 1 }
            frame()
        }
    }

    static func browserHeight(for viewportHeight: CGFloat) -> CGFloat {
        viewportHeight < 460 ? max(0, viewportHeight - 16) : max(420, viewportHeight - 40)
    }

    /// The browser's place on the page.
    static let place = "moldable-columns"

    /// The browser framed in the page's scroll, once an object is opened (a turn later:
    /// a new tree takes the page to its top first).
    private func frame() {
        guard let revealInPage else { return }
        Task { @MainActor in
            await Task.yield()
            revealInPage(Self.place)
        }
    }
}

/// A scroll view opened at its trailing edge (its newest column), where the system can
/// say so; its content's alignment is left alone.
private struct OpensAtTrailingEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, iOS 18, *) {
            content.defaultScrollAnchor(.trailing, for: .initialOffset)
        } else {
            content
        }
    }
}

extension View {
    /// A target a finger can hit: at least 44 points on a touch screen (the web's
    /// `pointer: coarse` rule); where there is a pointer, its whole box, not only the
    /// strokes of its text.
    public func fingerSized(alignment: Alignment = .center) -> some View {
        #if os(iOS)
        return self.frame(minWidth: 44, minHeight: 44, alignment: alignment).contentShape(Rectangle())
        #else
        return self.contentShape(Rectangle())
        #endif
    }
}

// MARK: moves

/// The moves an object may make from where it stands (`:moves`): the core says which
/// apply, a button each — panes as any button's — drawn side by side; none, nothing.
struct MovesPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        if !pane.children.isEmpty {
            HStack(spacing: 8) {
                ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(pane["label"]?.string ?? "Moves")
        }
    }
}

import MoldableCore
import SwiftUI

// The :markdown pane, drawn natively: the document as data
// (co.fwoar.moldable.markdown-data) — `["tag" {attrs} child ...]`, text as strings —
// drawn block by block with SwiftUI. CommonMark's nodes and GitHub's are drawn here;
// a node of an application's own dialect (a wiki's link, a note's mark) is drawn by
// what the application registers (`MarkdownExtensions`), and a node it does not know
// is drawn as its children. A node that carries "html" (a block whose content the
// server computed) is that HTML, an island.

/// A node of a document as data.
public extension JSON {
    /// The node's tag, when this is a node (a tag and its attributes).
    var markdownTag: String? {
        guard let a = array, a.count > 1, a[1].object != nil else { return nil }
        return a[0].string
    }
    var markdownAttrs: JSON { array.flatMap { $0.count > 1 ? $0[1] : nil } ?? [:] }
    var markdownChildren: [JSON] { Array((array ?? []).dropFirst(2)) }
    /// Its text without markup.
    var markdownText: String {
        if let s = string { return s }
        switch markdownTag {
        case "softbreak": return " "
        case "br": return "\n"
        default: return markdownChildren.map(\.markdownText).joined()
        }
    }
}

/// What an application adds to the drawing of Markdown: a drawing for a node of its
/// own dialect, inline (a run of text) or as a block. Registered once, with the
/// frame manager.
@MainActor
public final class MarkdownExtensions {
    public typealias Inline = @MainActor (JSON, MarkdownContext) -> AttributedString?
    public typealias Block = @MainActor (JSON, MarkdownContext) -> AnyView?
    public typealias Anchor = @MainActor (JSON) -> String?
    fileprivate var inlines: [String: Inline] = [:]
    fileprivate(set) var blocks: [String: Block] = [:]
    fileprivate var anchors: [String: Anchor] = [:]

    public init() {}
    public func inline(_ tag: String, _ draw: @escaping Inline) { inlines[tag] = draw }
    public func block(_ tag: String, _ draw: @escaping Block) { blocks[tag] = draw }
    /// An inline node that is a place (a note's mark): the id a scroll goes to, carried
    /// by the block it is in — a run of text has no places of its own to scroll to.
    public func anchor(_ tag: String, _ id: @escaping Anchor) { anchors[tag] = id }
}

/// What drawing one document needs: the pane's context, the extensions, and the
/// numbers of its notes.
@MainActor
public struct MarkdownContext {
    public let pane: PaneContext
    public let typeSize: DynamicTypeSize
    let extensions: MarkdownExtensions
    let notes: [String: Int]

    init(pane: PaneContext, extensions: MarkdownExtensions, notes: [String: Int], typeSize: DynamicTypeSize = .large) {
        self.pane = pane
        self.extensions = extensions
        self.notes = notes
        self.typeSize = typeSize
    }

    /// The places among inline nodes (`MarkdownExtensions.anchor`), in order.
    public func anchors(_ nodes: [JSON]) -> [String] {
        nodes.flatMap { node -> [String] in
            guard node.string == nil else { return [] }
            let own = node.markdownTag.flatMap { extensions.anchors[$0] }.flatMap { $0(node) }
            return (own.map { [$0] } ?? []) + anchors(node.markdownChildren)
        }
    }

    /// Inline nodes as one run of text: what a paragraph, a heading or a cell says.
    public func inline(_ nodes: [JSON]) -> AttributedString {
        nodes.reduce(into: AttributedString()) { $0.append(inline($1)) }
    }

    public func inline(_ node: JSON) -> AttributedString {
        if let s = node.string { return AttributedString(s) }
        guard let tag = node.markdownTag else { return AttributedString() }
        if let draw = extensions.inlines[tag], let drawn = draw(node, self) { return drawn }
        let attrs = node.markdownAttrs
        let inner = { inline(node.markdownChildren) }
        switch tag {
        case "softbreak": return AttributedString(" ")
        case "br": return AttributedString("\n")
        case "em": return intent(inner(), .emphasized)
        case "strong": return intent(inner(), .stronglyEmphasized)
        case "del": return intent(inner(), .strikethrough)
        case "code": return intent(inner(), .code)
        case "math":
            // the TeX as written, legibly, until there is a native drawing of math
            return intent(intent(inner(), .code), .emphasized)
        case "a":
            var a = inner()
            if let url = link(attrs["presentation"], otherwise: attrs["href"]?.string) { a.link = url }
            return a
        case "img":
            var a = AttributedString(attrs["alt"]?.string ?? node.markdownText)
            a.foregroundColor = .secondary
            return a
        case "task":
            return AttributedString(attrs["checked"]?.bool == true ? "☑ " : "☐ ")
        case "fnref":
            let id = attrs["id"]?.string ?? ""
            var a = AttributedString(notes[id].map(String.init) ?? id)
            a.baselineOffset = 6
            a.font = .caption2
            a.link = URL(string: "moldable-note:" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id))
            return a
        case "html":
            var a = AttributedString(node.markdownText)
            a.foregroundColor = .secondary
            return a
        default:
            if node.markdownChildren.isEmpty, let label = attrs["label"]?.string ?? attrs["text"]?.string {
                return AttributedString(label)
            }
            return inner()
        }
    }

    /// Where a link in the text goes: the select gesture on what it presents, where it
    /// presents something; else its address.
    public func link(_ presentation: JSON?, otherwise href: String?) -> URL? {
        if let presentation, presentation.isPresentation, let url = PresentationLink.url(for: presentation) { return url }
        return href.flatMap(URL.init(string:))
    }

    private func intent(_ a: AttributedString, _ i: InlinePresentationIntent) -> AttributedString {
        var a = a
        for run in a.runs { a[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(i) }
        return a
    }

    /// Draw nodes as blocks; a run of inline nodes among them (in a tight list's
    /// item) as one paragraph.
    public func blocks(_ nodes: [JSON]) -> AnyView {
        AnyView(MarkdownBlocks(nodes: nodes, ctx: self))
    }

    static let blockTags: Set<String> = [
        "p", "h", "ul", "ol", "li", "blockquote", "pre", "hr", "table",
        "html", "math-block", "div", "footnotes",
    ]
    func isBlock(_ node: JSON) -> Bool {
        guard let tag = node.markdownTag else { return false }
        return MarkdownContext.blockTags.contains(tag) || extensions.blocks[tag] != nil
            || node.markdownAttrs["html"]?.string != nil
    }
}

struct MarkdownBlocks: View {
    let nodes: [JSON]
    let ctx: MarkdownContext

    /// Between a block and the next.
    static let spacing: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            ForEach(Array(ctx.grouped(nodes).enumerated()), id: \.offset) { _, node in
                MarkdownBlock(node: node, ctx: ctx)
            }
        }
    }
}

struct MarkdownBlock: View {
    let node: JSON
    let ctx: MarkdownContext
    @Environment(\.headingsAreRows) private var headingsAreRows

    /// What a list puts before its item at `i`.
    static func marker(_ list: JSON, _ i: Int) -> String {
        list.markdownTag == "ol" ? "\(Int(list.markdownAttrs["start"]?.number ?? 1) + i)." : "•"
    }

    var body: some View {
        let attrs = node.markdownAttrs
        let children = node.markdownChildren
        if let tag = node.markdownTag, let draw = ctx.extensions.blocks[tag], let drawn = draw(node, ctx) {
            drawn
        } else if let html = attrs["html"]?.string {
            Island(html: html, ctx: ctx.pane)
        } else {
            switch node.markdownTag {
            case "h":
                let level = Int(attrs["level"]?.number ?? 1)
                FigureText.text(ctx.inline(children))
                    .font(MarkdownBlock.headingFont(level))
                    .padding(.top, level <= 2 ? 8 : 4)
                    .accessibilityAddTraits(.isHeader)
                    .presenting(attrs["presentation"], ctx: ctx.pane)
                    .id(attrs["id"]?.string ?? "")
                    // where it is, for the heading being read (a heading index follows it)
                    .onGeometryChange(for: Double.self) {
                        Double($0.frame(in: .scrollView).minY)
                    } action: { top in
                        if !headingsAreRows, let id = attrs["id"]?.string, !id.isEmpty { ctx.pane.session.heading(id, isAt: top) }
                    }
            case "p":
                if children.count == 1, children[0].markdownTag == "img",
                    let src = children[0].markdownAttrs["src"]?.string, let url = URL(string: src), url.scheme != nil
                {
                    AsyncImage(url: url) {
                        $0.resizable().scaledToFit()
                    } placeholder: {
                        Text(ctx.inline(children))
                    }
                    .frame(maxWidth: 560, alignment: .leading)
                } else {
                    Prose(text: ctx.inline(children), ctx: ctx.pane)
                        // the places in it, where a scroll can go
                        .background(alignment: .topLeading) {
                            ForEach(ctx.anchors(children), id: \.self) { Color.clear.frame(width: 1, height: 1).id($0) }
                        }
                }
            case "ul", "ol":
                VStack(alignment: .leading, spacing: attrs["tight"]?.bool == true ? 4 : 8) {
                    ForEach(Array(children.enumerated()), id: \.offset) { i, item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(MarkdownBlock.marker(node, i))
                                .foregroundStyle(.secondary).monospacedDigit()
                            ctx.blocks(item.markdownChildren)
                        }
                    }
                }
            case "li":
                ctx.blocks(children)
            case "blockquote":
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 1.5).fill(.secondary.opacity(0.35)).frame(width: 3)
                    ctx.blocks(children).foregroundStyle(.secondary).environment(\.proseIsSetBack, true)
                }
                .fixedSize(horizontal: false, vertical: true)
            case "pre" where attrs["text"]?.bool == true:
                // a text kept as it was laid out (a plain file, an extraction), not code:
                // read and selected as prose, its marks drawn, at the text's own breaks
                Prose(text: ctx.inline(children).mergingAttributes(AttributeContainer().font(.callout.monospaced())), ctx: ctx.pane)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case "pre":
                let code = Text(node.markdownText.hasSuffix("\n") ? String(node.markdownText.dropLast()) : node.markdownText)
                    .font(.callout.monospaced())
                    .selectableText()
                    .padding(10)
                SidewaysIfWide { code.fixedSize() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.secondary.opacity(0.08)))
                    .presenting(attrs["presentation"], ctx: ctx.pane)
            case "hr":
                Divider()
            case "math-block":
                Text(node.markdownText).font(.body.monospaced()).italic()
                    .selectableText()
                    .frame(maxWidth: .infinity)
            case "html":
                Island(html: node.markdownText, ctx: ctx.pane)
            case "table":
                MarkdownTable(table: node, ctx: ctx).presenting(attrs["presentation"], ctx: ctx.pane)
            default:
                ctx.blocks(children)
            }
        }
    }

    static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .largeTitle.bold()
        case 2: return .title2.bold()
        case 3: return .title3.bold()
        default: return .headline
        }
    }
}

struct MarkdownTable: View {
    let table: JSON
    let ctx: MarkdownContext

    var body: some View {
        let rows: [(head: Bool, cells: [JSON])] = table.markdownChildren.flatMap { part in
            part.markdownChildren.filter { $0.markdownTag == "tr" }.map { (part.markdownTag == "thead", $0.markdownChildren) }
        }
        SidewaysIfWide {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
                            CellText(text: ctx.inline(cell.markdownChildren), ctx: ctx.pane)
                                .fontWeight(row.head ? .semibold : .regular)
                                .multilineTextAlignment(MarkdownTable.alignment(cell))
                                .frame(maxWidth: .infinity, alignment: MarkdownTable.frameAlignment(cell))
                                .modifier(WrapsWithin(width: MarkdownTable.cellWidth))
                                .gridColumnAlignment(MarkdownTable.horizontal(cell))
                        }
                    }
                    if row.head { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }
            .padding(.vertical, 2)
            .fixedSize()
        }
    }

    /// The widest a cell is before its text wraps.
    static let cellWidth: CGFloat = 360

    static func alignment(_ cell: JSON) -> TextAlignment {
        switch cell.markdownAttrs["align"]?.string {
        case "right": .trailing
        case "center": .center
        default: .leading
        }
    }
    static func frameAlignment(_ cell: JSON) -> Alignment {
        switch cell.markdownAttrs["align"]?.string {
        case "right": .trailing
        case "center": .center
        default: .leading
        }
    }
    static func horizontal(_ cell: JSON) -> HorizontalAlignment {
        switch cell.markdownAttrs["align"]?.string {
        case "right": .trailing
        case "center": .center
        default: .leading
        }
    }
}

/// Content at its own width where the box has room for it; scrolled sideways where
/// it has not (a wide table, a long line of code on a phone).
/// A cell as wide as its text, up to `width`, and as tall as the text is when it
/// wraps at the width it is given. A table is drawn at its ideal size (nothing is
/// proposed to it), and `.frame(maxWidth:)` alone then clips the text's one-line
/// ideal width while keeping its one-line height: a wrapped cell spills over the
/// rows beside it. This asks the text again at the width it will have.
struct WrapsWithin: ViewModifier {
    let width: CGFloat
    func body(content: Content) -> some View {
        WrapsWithinLayout(width: width) { content }
    }
}

private struct WrapsWithinLayout: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(.unspecified).width
        let given = min(proposal.width ?? ideal, ideal, width)
        return view.sizeThatFits(ProposedViewSize(width: given, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let given = ProposedViewSize(width: bounds.width, height: bounds.height)
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: given)
    }
}

struct SidewaysIfWide<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            content()
            ScrollView(.horizontal) { content() }
        }
    }
}

/// The :markdown pane: a document drawn natively; a piece of text, or a file that is
/// not Markdown, as its drawing (the pane's "html", an island, drawn before this is
/// asked); a page whose text is not at hand, waiting.
struct MarkdownPane: View {
    let pane: JSON
    let ctx: PaneContext
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let doc = pane["doc"] {
            let attrs = doc.markdownAttrs
            let order = (attrs["order"]?.array ?? []).compactMap(\.string)
            let notes = Dictionary(order.enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: { a, _ in a })
            let mctx = MarkdownContext(pane: ctx, extensions: ctx.manager.markdown, notes: notes, typeSize: typeSize)
            let name = pane["object"]?.string ?? ""
            let rows = mctx.rows(doc, of: name)
            let long = rows.count >= MarkdownRowsView.least
            VStack(alignment: .leading, spacing: 10) {
                if long {
                    // (another document is another stack: none of its rows are this one's)
                    MarkdownRowsView(rows: rows, name: name, ctx: mctx).id(name + " rows")
                } else {
                    mctx.blocks(doc.markdownChildren)
                }
                if !long, !order.isEmpty {
                    Divider().padding(.top, 8)
                    ForEach(order, id: \.self) { id in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(notes[id] ?? 0).").font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                            mctx.blocks(attrs["footnotes"]?[id]?.array ?? []).font(.footnote)
                        }
                        .id("fn-" + id)
                    }
                }
            }
            // the whole width of its container: a measure or a margin is the structure's
            // that holds it, never the component's
            .frame(maxWidth: .infinity, alignment: .leading)
            // a link: through the context (a presentation's is the select gesture on it)
            .environment(\.openURL, OpenURLAction { url in ctx.open(url) })
        } else if pane["waiting"] != nil {
            ProgressView().frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(pane["empty"]?.string ?? "").foregroundStyle(.secondary)
        }
    }
}

/// A cell's text: on the Mac its links are presentations, as a paragraph's are.
private struct CellText: View {
    let text: AttributedString
    let ctx: PaneContext

    var body: some View {
        #if os(macOS)
        PreviewingText(text: text, pane: ctx)
        #else
        FigureText.text(text)
        #endif
    }
}

/// A paragraph: on iOS, drawn uniformly through `SelectableProse` (supporting passage
/// actions when `proseIsShown`, iPad pointer hover previews, and full presentation/system
/// link menus); on macOS, `PreviewingText`.
struct Prose: View {
    let text: AttributedString
    let ctx: PaneContext
    @Environment(\.proseIsShown) private var shown

    var body: some View {
        #if os(iOS)
        SelectableProse(text: text, ctx: ctx, allowsSelectionActions: shown)
        #else
        PreviewingText(text: text, pane: ctx).selectableText()
        #endif
    }
}

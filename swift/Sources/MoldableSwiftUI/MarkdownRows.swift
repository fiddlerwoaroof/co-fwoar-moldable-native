import MoldableCore
import SwiftUI

// A long document drawn a row at a time, as it comes into view. Laid out whole, a long
// page holds the main thread for as long as it takes to measure every line of it; here
// its blocks — and the blocks of its lists' items, one list being often most of a page —
// are the rows of a lazy stack, spaced and indented as the blocks drawn whole are. What
// is not drawn cannot say where it is, so a row says which heading it is under
// (`ReadingPlace`), and which places are in it (`PagePlaces`).

/// One row of a document drawn lazily: a block, and what it stands under.
struct MarkdownRow: Identifiable, Equatable {
    /// A list's marker, as wide as it is in every row of its item and seen in the first.
    struct Marker: Equatable {
        let text: String
        var shown: Bool
    }

    /// What a scroll goes to: a heading's id, a note's (`fn-…`), else the row's own.
    let id: String
    let node: JSON
    var markers: [Marker] = []
    /// The space under it, to the next.
    var below: CGFloat = 0
    var isNote = false
    /// The heading it is, or is under.
    var section: String?
    /// The places inside it a scroll may go to, which its own id does not name.
    var places: [String] = []
}

extension MarkdownContext {
    /// Consecutive inline nodes made one paragraph, among blocks.
    func grouped(_ nodes: [JSON]) -> [JSON] {
        nodes.reduce(into: []) { out, node in
            if isBlock(node) { out.append(node); return }
            if let last = out.last, last.markdownTag == "p", last.markdownAttrs["grouped"]?.bool == true {
                out[out.count - 1] = .array((last.array ?? []) + [node])
            } else {
                out.append(["p", ["grouped": true], node])
            }
        }
    }

    /// A document as rows; `of` names it, so its rows' own ids are no other document's.
    func rows(_ doc: JSON, of name: String) -> [MarkdownRow] {
        var rows: [MarkdownRow] = []
        var taken: Set<String> = []
        var section: String?

        func add(_ node: JSON, _ markers: [MarkdownRow.Marker], above: CGFloat, note: String? = nil) {
            if let last = rows.indices.last { rows[last].below = above }
            let own = note.map { "fn-" + $0 } ?? (node.markdownTag == "h" ? node.markdownAttrs["id"]?.string : nil)
            let id = own.flatMap { $0.isEmpty || taken.contains($0) ? nil : $0 } ?? "\(name) row \(rows.count)"
            taken.insert(id)
            let headings = headings(in: node)
            rows.append(
                MarkdownRow(
                    id: id, node: node, markers: markers, isNote: note != nil, section: headings.first ?? section,
                    places: (headings + anchors([node])).filter { !taken.contains($0) }))
            section = headings.last ?? section
        }
        /// Blocks one under another, `above` the first of them, each after `markers` (those
        /// of the items it is in: seen in the item's first row only).
        func lay(_ nodes: [JSON], _ markers: [MarkdownRow.Marker], above: CGFloat) {
            var markers = markers
            var above = above
            for node in grouped(nodes) {
                if let items = items(of: node) {
                    for (i, item) in items.enumerated() {
                        let space = i == 0 ? above : (node.markdownAttrs["tight"]?.bool == true ? 4 : 8)
                        let mine = markers + [.init(text: MarkdownBlock.marker(node, i), shown: true)]
                        if item.markdownChildren.isEmpty {
                            add(["p", [:]], mine, above: space)
                        } else {
                            lay(item.markdownChildren, mine, above: space)
                        }
                        for m in markers.indices { markers[m].shown = false }
                    }
                } else {
                    add(node, markers, above: above)
                    for m in markers.indices { markers[m].shown = false }
                }
                above = MarkdownBlocks.spacing
            }
        }

        lay(doc.markdownChildren, [], above: 0)
        let attrs = doc.markdownAttrs
        let order = (attrs["order"]?.array ?? []).compactMap(\.string)
        if !order.isEmpty {
            add(["hr", [:]], [], above: MarkdownBlocks.spacing + 8)
            for id in order {
                add(
                    .array(["footnote", [:]] + (attrs["footnotes"]?[id]?.array ?? [])),
                    [.init(text: "\(notes[id] ?? 0).", shown: true)], above: MarkdownBlocks.spacing, note: id)
            }
        }
        return rows
    }

    /// A list's items, where its drawing is this port's own (nil for what is not a list).
    private func items(of node: JSON) -> [JSON]? {
        guard let tag = node.markdownTag, tag == "ul" || tag == "ol", extensions.blocks[tag] == nil,
            node.markdownAttrs["html"] == nil, !node.markdownChildren.isEmpty
        else { return nil }
        return node.markdownChildren
    }

    private func headings(in node: JSON) -> [String] {
        guard let tag = node.markdownTag else { return [] }
        if tag == "h" { return (node.markdownAttrs["id"]?.string).flatMap { $0.isEmpty ? nil : [$0] } ?? [] }
        // (a paragraph holds none: not looked through)
        return tag == "p" ? [] : node.markdownChildren.flatMap(headings)
    }
}

/// A document's rows, those in view (and a few beside them) drawn.
struct MarkdownRowsView: View {
    let rows: [MarkdownRow]
    let name: String
    let ctx: MarkdownContext
    @State private var place = ReadingPlace()
    @Environment(\.pagePlaces) private var places

    /// How many rows a document has before it is drawn this way: a note, a card, a short
    /// page is laid out whole, and has a size of its own.
    static let least = 30

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                MarkdownRowView(row: row, ctx: ctx, place: place)
            }
        }
        .environment(\.headingsAreRows, true)
        // all of it scrolled past, to what is under it: no row is drawn to say so
        .onGeometryChange(for: Bool.self) {
            Double($0.frame(in: .scrollView).maxY) <= Session.readingLine
        } action: { passed in
            if passed { place.passed(in: ctx.pane.session) }
        }
        .onChange(of: rows, initial: true) { _, now in
            place.lay(now, in: ctx.pane.session)
            places?.hold(now, of: name)
        }
        .onDisappear { places?.hold([], of: name) }
    }
}

private struct MarkdownRowView: View {
    let row: MarkdownRow
    let ctx: MarkdownContext
    let place: ReadingPlace

    var body: some View {
        drawn
            .padding(.bottom, row.below)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self) {
                Double($0.frame(in: .scrollView).minY) <= Session.readingLine
            } action: { above in
                place.row(row.id, isAbove: above, in: ctx.pane.session)
            }
            .onAppear { place.row(row.id, in: ctx.pane.session) }
    }

    @ViewBuilder private var drawn: some View {
        if row.isNote {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(row.markers.first?.text ?? "").font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                ctx.blocks(row.node.markdownChildren).font(.footnote)
            }
        } else if row.markers.isEmpty {
            MarkdownBlock(node: row.node, ctx: ctx)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ForEach(Array(row.markers.enumerated()), id: \.offset) { _, marker in
                    Text(marker.text).foregroundStyle(.secondary).monospacedDigit()
                        .opacity(marker.shown ? 1 : 0)
                        .accessibilityHidden(!marker.shown)
                }
                MarkdownBlock(node: row.node, ctx: ctx)
            }
        }
    }
}

/// The heading being read in a document drawn lazily: the one the last row at or above the
/// reading line is under. A heading scrolled past may be drawn no more, and one jumped over
/// never was, so it is asked of the rows that are drawn and not of the headings. The rows
/// are in order: what one says of itself is so of those before it (it is above the line) or
/// after it (it is not), whatever they last said.
@MainActor
final class ReadingPlace {
    private var order: [String: Int] = [:]
    private var sections: [String?] = []
    private var above: [String: Bool] = [:]
    /// The last row above the line.
    private var at = 0
    private var said: String?

    func lay(_ rows: [MarkdownRow], in session: Session) {
        order = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        sections = rows.map(\.section)
        at = min(at, max(0, rows.count - 1))
        said = nil
        if !above.isEmpty { say(in: session) }
    }

    /// A row drawn, or moved across the line: whether it is above it (nil: as it last said).
    func row(_ id: String, isAbove: Bool? = nil, in session: Session) {
        if let isAbove { above[id] = isAbove }
        guard let i = order[id], let isAbove = above[id] else { return }
        at = isAbove ? max(at, i) : min(at, max(0, i - 1))
        say(in: session)
    }

    /// Every row is above the line.
    func passed(in session: Session) {
        at = max(0, sections.count - 1)
        say(in: session)
    }

    /// The heading being read; before the first, the first. Nil where there is none.
    var reading: String? {
        guard sections.indices.contains(at) else { return nil }
        return sections[at] ?? sections.lazy.compactMap { $0 }.first
    }

    private func say(in session: Session) {
        guard let reading, reading != said else { return }
        said = reading
        session.isReading(reading)
    }
}

/// Where a place is that is not drawn: the row that holds it, by the place's id — what a
/// scroll goes to first, the place itself being there once the row is.
@MainActor
final class PagePlaces {
    private var held: [String: [String: String]] = [:]
    private var goings = 0

    func hold(_ rows: [MarkdownRow], of document: String) {
        held[document] =
            rows.isEmpty
            ? nil
            : Dictionary(rows.flatMap { row in row.places.map { ($0, row.id) } }, uniquingKeysWith: { a, _ in a })
    }

    func row(holding place: String) -> String? { held.values.lazy.compactMap { $0[place] }.first }

    /// Go no further to the place last asked for: the reader scrolls.
    func letGo() { goings += 1 }

    /// Bring a place to the top of the scroll: first by the heights guessed of what was
    /// never drawn, then, once what is there is drawn, to the place itself.
    func go(to id: String, by proxy: ScrollViewProxy, animation: Animation? = nil) {
        goings += 1
        let mine = goings
        withAnimation(animation) {
            proxy.scrollTo(row(holding: id) ?? id, anchor: .top)
        } completion: {
            Task { [weak self] in
                // (more than once: the first may itself draw what was guessed. The row again
                // before a place inside it: the animation may be done before the row it
                // goes to is drawn, and a scroll to what is not there stops where it is)
                for _ in 0..<3 {
                    guard let self, goings == mine else { return }
                    if let row = row(holding: id) {
                        proxy.scrollTo(row, anchor: .top)
                        try? await Task.sleep(for: .milliseconds(20))
                        guard goings == mine else { return }
                    }
                    proxy.scrollTo(id, anchor: .top)
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }
    }
}

/// A scroll whose reader takes hold of it goes nowhere else.
struct LetsGo: ViewModifier {
    let places: PagePlaces

    func body(content: Content) -> some View {
        if #available(macOS 15, iOS 18, *) {
            content.onScrollPhaseChange { _, now in
                if now == .tracking || now == .interacting { places.letGo() }
            }
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    /// The places of the page's scroll (`FollowingScroll`'s, `MoldableView`'s).
    @Entry var pagePlaces: PagePlaces?
    /// Whether the headings drawn here are rows of a document drawn lazily: their rows
    /// say what is being read.
    @Entry var headingsAreRows = false
}

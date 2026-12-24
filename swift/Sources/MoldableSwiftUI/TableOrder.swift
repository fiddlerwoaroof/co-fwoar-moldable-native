import Foundation
import MoldableCore
import SwiftUI

/// How a table stands where its document holds that in a slot (`:table`'s `:sort`):
/// the pane says the column it is sorted by, which way, how many of its rows it shows
/// and how many there are, and a gadget for each heading and for "more" — each a
/// command that puts another order in the slot, after which the document is drawn
/// again (by the server, or by the core offline) with its rows in that order. A port
/// sorts nothing itself there: it shows the rows as they come, marks the heading and
/// runs the gadgets. A table drawn through its document with no such slot (`:views`
/// and no `:sort`) says how it stands all the same and has no gadgets: it shows the rows
/// the web shows and is not sorted by a heading (`sortable`). Any other table has no
/// order in its pane, and a port sorts the rows it was given by its own headings
/// (`sorted`).
public struct TableOrder: Equatable {
    /// The column the rows are sorted by.
    public let column: Int
    public let desc: Bool
    /// How many rows are shown, of how many.
    public let shown: Int
    public let total: Int
    let heads: [JSON]
    let further: JSON?

    /// A table pane's order, or nil where the document does not hold one.
    public init?(_ pane: JSON) {
        guard let order = pane["order"], let column = order["column"]?.number else { return nil }
        self.column = Int(column)
        desc = order["desc"]?.bool == true
        shown = order["shown"]?.number.map { Int($0) } ?? 0
        total = order["total"]?.number.map { Int($0) } ?? 0
        heads = order["heads"]?.array ?? []
        further = order["more"]
    }

    /// The gadget of a column's heading: pressed, the table is sorted by that column
    /// (the other way where it already is).
    public func head(_ at: Int) -> Gadget? {
        heads.indices.contains(at) ? Gadget(heads[at]) : nil
    }

    /// Whether a heading changes the order: the document holds it in a slot.
    public var sortable: Bool { !heads.isEmpty }

    /// The gadget that shows more rows, where there are more than are shown.
    public var more: Gadget? { further.map(Gadget.init) }

    /// The line under a table that does not show all its rows, as the web's says it.
    public var line: String? {
        total > shown ? "showing \(shown) of \(total) rows" : nil
    }

    /// A port's own sort of a table whose document holds no order.
    public struct Local: Equatable {
        public var column: Int
        public var ascending: Bool
        public init(column: Int, ascending: Bool) {
            self.column = column
            self.ascending = ascending
        }
    }

    /// What a cell says, to sort and type-select by: an object's title, else the value.
    public static func text(_ cell: JSON?) -> String {
        guard let cell else { return "" }
        return cell.isPresentation ? cell.presentationTitle : cell.text
    }

    /// The rows of a table pane that hold what is chosen from it (a list-detail's detail
    /// shows it; the core says which, `"chosen"`: indexes into its rows), or nil where the
    /// table holds no choice — it is in no list-detail and names no slot for one.
    public static func chosen(_ pane: JSON) -> Set<JSON>? {
        guard let at = pane["chosen"]?.array else { return nil }
        let rows = pane["rows"]?.array ?? []
        return Set(at.compactMap { $0.number.map(Int.init) }.filter(rows.indices.contains).map { rows[$0] })
    }

    /// Rows sorted by what a column's cells say (as the Finder sorts names), or as
    /// given where no order is asked for.
    public static func sorted(_ rows: [JSON], by order: Local?) -> [JSON] {
        guard let order else { return rows }
        return rows.sorted { a, b in
            let x = text(a.array.flatMap { $0.indices.contains(order.column) ? $0[order.column] : nil })
            let y = text(b.array.flatMap { $0.indices.contains(order.column) ? $0[order.column] : nil })
            let result = x.localizedStandardCompare(y)
            return order.ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }
}

/// A table: AppKit's on the Mac, a grid or a card for each row elsewhere.
struct TablePane: View {
    let pane: JSON
    let ctx: PaneContext
    /// How a table with no order of the document's is sorted here: by a heading.
    @State private var local: TableOrder.Local?
    /// How wide it is drawn.
    @State private var room: CGFloat?

    var body: some View {
        let columns = pane["columns"]?.array ?? []
        let given = pane["rows"]?.array ?? []
        // where the document holds the order (a `:sort` slot) the rows come in it and
        // a heading is a command; otherwise the table sorts what it has
        let order = TableOrder(pane)
        let chosen = TableOrder.chosen(pane)
        if given.isEmpty {
            Text("no results").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                #if os(macOS)
                // AppKit's table (sorted, resized, typed into, dragged from), its columns as
                // wide as what they hold; stacked rows where they do not fit side by side
                let sizes = MacTable.Sizes(columns: columns.map(\.text), rows: given)
                Group {
                    if let widths = sizes.widths(in: room ?? .infinity) {
                        MacTable(columns: columns, rows: given, order: order, chosen: chosen, ctx: ctx, widths: widths)
                            .frame(height: sizes.height(widths, ctx: ctx))
                    } else {
                        cards(columns, order == nil ? TableOrder.sorted(given, by: local) : given, order, chosen)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { room = $0 }
                #else
                let rows = order == nil ? TableOrder.sorted(given, by: local) : given
                // a grid where the box is wide enough for it; else a card per row (a phone)
                ViewThatFits(in: .horizontal) {
                    grid(columns, rows, order, chosen).fixedSize(horizontal: true, vertical: false)
                    cards(columns, rows, order, chosen)
                }
                #endif
                if let order, let line = order.line {
                    HStack(spacing: 8) {
                        Text(line).font(.caption.monospaced()).foregroundStyle(.secondary)
                        if let more = order.more {
                            Button(more.label ?? "more") { ctx.activate(more) }
                                .disabled(!ctx.enabled(more))
                                .fingerSized()
                        }
                    }
                }
            }
        }
    }

    /// What a heading shows: its name, and which way the table is sorted where it is
    /// sorted by it.
    private func mark(_ at: Int, _ order: TableOrder?) -> String {
        let desc = order.flatMap { $0.column == at ? $0.desc : nil } ?? local.flatMap { $0.column == at ? !$0.ascending : nil }
        return desc.map { $0 ? " ↓" : " ↑" } ?? ""
    }

    /// A heading pressed: the document's command where it holds the order, else this
    /// table's own sort (again: the other way).
    private func press(_ at: Int, _ order: TableOrder?) {
        if let order {
            if let head = order.head(at) { ctx.activate(head) }
        } else {
            local = TableOrder.Local(column: at, ascending: local.map { $0.column == at ? !$0.ascending : true } ?? true)
        }
    }

    /// The context a row is drawn in: one that holds what is chosen shows its object
    /// chosen (as a column browser shows its selection: `PaneContext.opened`).
    private func context(_ row: JSON, _ chosen: Set<JSON>?) -> PaneContext {
        guard chosen?.contains(row) == true, let object = row.array?.first(where: \.isPresentation)?["object"]?.string
        else { return ctx }
        var c = ctx
        c.opened = object
        return c
    }

    private func cards(_ columns: [JSON], _ rows: [JSON], _ order: TableOrder?, _ chosen: Set<JSON>?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // no headings to press in a column of cards: a menu of them (none where
            // the document draws the table and holds no order to change)
            if order?.sortable != false {
                Menu {
                    ForEach(Array(columns.enumerated()), id: \.offset) { i, c in
                        Button(c.text + mark(i, order)) { press(i, order) }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down").font(.callout)
                }
                .fingerSized()
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let cells = row.array ?? []
                let isChosen = chosen?.contains(row) == true
                let ctx = context(row, chosen)
                VStack(alignment: .leading, spacing: 2) {
                    if let head = cells.first { Cell(cell: head, ctx: ctx).font(.body.weight(.medium)) }
                    ForEach(Array(cells.dropFirst().enumerated()), id: \.offset) { i, cell in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(columns.indices.contains(i + 1) ? columns[i + 1].text : "").font(.caption).foregroundStyle(.secondary)
                            Cell(cell: cell, ctx: ctx)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background {
                    // the card of what is chosen, as a list marks its selection
                    RoundedRectangle(cornerRadius: 6).fill(
                        isChosen ? AnyShapeStyle(Color.accentColor.opacity(0.15)) : AnyShapeStyle(.background))
                }
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }

    private func grid(_ columns: [JSON], _ rows: [JSON], _ order: TableOrder?, _ chosen: Set<JSON>?) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                ForEach(Array(columns.enumerated()), id: \.offset) { i, c in
                    if order?.sortable == false {
                        // the document draws it and holds no order: a heading is its name
                        Text(c.text + mark(i, order)).font(.caption.bold()).foregroundStyle(.secondary)
                    } else {
                        Button {
                            press(i, order)
                        } label: {
                            Text(c.text + mark(i, order)).font(.caption.bold()).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .fingerSized(alignment: .leading)
                        .accessibilityHint("sorts by this column")
                    }
                }
            }
            Divider()
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let ctx = context(row, chosen)
                GridRow {
                    ForEach(Array((row.array ?? []).enumerated()), id: \.offset) { _, cell in Cell(cell: cell, ctx: ctx) }
                }
            }
        }
    }
}

#if os(macOS)
import AppKit
import MoldableCore
import SwiftUI
import UniformTypeIdentifiers

// A table pane on the Mac, drawn by AppKit's table: its columns made from the pane,
// sortable, each as wide as what it holds or as a reader last made it — sorted by the document
// where it holds the order (`TableOrder`: a heading clicked is its command, and the rows
// come sorted), else by the table itself; each cell the same
// presentation as anywhere else (a hosting view, reused), so a click or a menu on an
// object goes through the one command loop; type-select on the first column; a row
// opened (double-click, Return) is its object selected; a row dragged is its object,
// on the pasteboard as a presentation and as text. Where what is chosen from the table is
// shown beside it (a list-detail's detail; the pane's `chosen`), its row is the table's
// selection, drawn as AppKit draws one; and a row the reader selects (a click beside its
// object, the arrow keys) is its object selected, as a Mac list chooses what its detail
// shows. A selection made because the state says so runs nothing. Elsewhere `TablePane`
// draws it.

/// The pasteboard's kind for an object of the framework, as JSON (its presentation):
/// what a row or a presentation dragged carries, and what a drop gives its command.
public let presentationPasteboardType = NSPasteboard.PasteboardType(UTType.moldablePresentation.identifier)

struct MacTable: NSViewRepresentable {
    let columns: [JSON]
    let rows: [JSON]
    /// How the table stands where the document holds it: nil, and it sorts itself.
    var order: TableOrder?
    /// The rows that hold what is chosen from the table, or nil where it holds no choice.
    var chosen: Set<JSON>?
    let ctx: PaneContext
    /// Each column's width (`Sizes`).
    var widths: [CGFloat] = []

    /// What a table's columns need, measured from what their cells say.
    struct Sizes {
        /// What AppKit's inset table keeps: at its sides, and between two columns.
        static let sides: CGFloat = 20
        static let between: CGFloat = 17
        static let cell: CGFloat = 5
        /// The rows measured: enough to know a column by.
        static let sampled = 200

        let names: [String]
        let given: [JSON]
        let natural: [CGFloat]
        let least: [CGFloat]

        init(columns: [String], rows given: [JSON]) {
            names = columns
            self.given = given
            let font = NSFont.preferredFont(forTextStyle: .body)
            func wide(_ text: String, _ font: NSFont) -> CGFloat {
                // (a long text wraps whatever its column: its whole length says nothing more)
                let line = text.prefix(400).split(whereSeparator: \.isNewline).max { $0.count < $1.count } ?? ""
                return ceil((String(line) as NSString).size(withAttributes: [.font: font]).width)
            }
            let cells = given.prefix(Self.sampled).map { row in
                let cells = row.array ?? []
                // (a cell shown by a view of its own: a card's width)
                return columns.indices.map { i in cells[safe: i].map { $0["pane"] != nil ? 320 : wide(TableOrder.text($0), font) } ?? 0 }
            }
            let heads = columns.map { wide($0, .preferredFont(forTextStyle: .subheadline)) + 14 }
            let held = columns.indices.map { i in cells.map { $0[i] }.max() ?? 0 }
            natural = zip(heads, held).map { max($0, $1) + Self.cell }
            // a word or two of a short column, a few of one that holds sentences
            least = zip(heads, held).map { max($0, $1 > 240 ? 140 : 90) + Self.cell }
        }

        /// The columns' widths in `room`, those a reader set as they were left -> nil
        /// where the columns do not fit side by side.
        func widths(in room: CGFloat) -> [CGFloat]? {
            let set = Remembered.widths(names)
            let room = room - Self.sides - Self.between * CGFloat(names.count)
            if set.isEmpty { return Widths.columns(natural: natural, least: least, room: room) }
            let wish = names.indices.map { set[names[$0]] ?? natural[$0] }
            let least = names.indices.map { set[names[$0]] ?? least[$0] }
            return Widths.columns(natural: wish, least: least, room: room)
                ?? Widths.columns(natural: natural, least: self.least, room: room)
        }

        /// How tall the table is drawn in a page: its heading and its rows, up to a
        /// screenful, then it scrolls on its own.
        @MainActor
        func height(_ widths: [CGFloat], ctx: PaneContext) -> CGFloat {
            var tall: CGFloat = 42
            for row in given where tall < 520 { tall += MacTable.height(of: row, widths, ctx: ctx) + MacTable.gap }
            return min(tall, 520)
        }
    }

    /// The room between two rows.
    static let gap: CGFloat = 2

    /// How tall a row is in columns of some widths: as its fullest cell wraps, three
    /// lines at most; a cell shown by a view of its own, as tall as the view.
    @MainActor
    static func height(of row: JSON, _ widths: [CGFloat], ctx: PaneContext) -> CGFloat {
        let font = NSFont.preferredFont(forTextStyle: .body)
        let line = ceil(font.ascender - font.descender + font.leading)
        var tall = line
        for (cell, width) in zip(row.array ?? [], widths) {
            let room = max(1, width - Sizes.cell)
            if cell["pane"] != nil {
                let view = NSHostingController(rootView: Cell(cell: cell, ctx: ctx))
                tall = max(tall, view.sizeThatFits(in: CGSize(width: room, height: .greatestFiniteMagnitude)).height)
            } else {
                // (no more of it than three lines could show)
                let text = String(TableOrder.text(cell).prefix(1200)) as NSString
                let box = text.boundingRect(
                    with: CGSize(width: room, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
                    attributes: [.font: font])
                tall = max(tall, min(3, (box.height / line).rounded()) * line)
            }
        }
        return ceil(tall) + 6
    }

    /// The widths a reader gave a table's columns, by the set of columns it has.
    enum Remembered {
        private static func key(_ names: [String]) -> String { "moldable-columns:" + names.joined(separator: "\u{1F}") }
        static func widths(_ names: [String]) -> [String: CGFloat] {
            (UserDefaults.standard.dictionary(forKey: key(names)) as? [String: Double] ?? [:]).mapValues { CGFloat($0) }
        }
        static func set(_ width: CGFloat, of name: String, in names: [String]) {
            var all = widths(names).mapValues(Double.init)
            all[name] = Double(width)
            UserDefaults.standard.set(all, forKey: key(names))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = OpenTable()
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.usesAutomaticRowHeights = false  // (a hosted view is measured as one line: `height(of:)`)
        table.intercellSpacing = NSSize(width: Sizes.between, height: Self.gap)
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.allowsMultipleSelection = false
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.open(_:))
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .link], forLocal: true)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(columns: columns.map(\.text), rows: rows, order: order, chosen: chosen, ctx: ctx)
        context.coordinator.size(widths)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var table: OpenTable?
        var names: [String] = []
        var given: [JSON] = []
        var shown: [JSON] = []
        var ctx: PaneContext?
        var order: TableOrder?
        var chosen: Set<JSON>?
        private var sizing = false
        /// While the table is given the selection the state says: nothing is run for it.
        private var marking = false

        func update(columns: [String], rows: [JSON], order: TableOrder?, chosen: Set<JSON>?, ctx: PaneContext) {
            self.ctx = ctx
            let moved = chosen != self.chosen
            self.chosen = chosen
            defer { mark(reveal: moved) }
            guard let table else { return }
            // whether the document sorts it decides what a heading is: made again if that changed
            if columns != names || (order == nil) != (self.order == nil) {
                names = columns
                for c in table.tableColumns { table.removeTableColumn(c) }
                for (i, name) in columns.enumerated() {
                    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c\(i)"))
                    column.title = name
                    column.minWidth = 40
                    // the document's order: a heading clicked is its command (`didClick`)
                    if order == nil { column.sortDescriptorPrototype = NSSortDescriptor(key: "\(i)", ascending: true) }
                    table.addTableColumn(column)
                }
            }
            self.order = order
            given = rows
            if let order {
                // the rows as they came, the heading of the column they are sorted by marked
                table.sortDescriptors = []
                for (i, column) in table.tableColumns.enumerated() {
                    let at = Int(column.identifier.rawValue.dropFirst())
                    let name = order.desc ? "NSDescendingSortIndicator" : "NSAscendingSortIndicator"
                    table.setIndicatorImage(at == order.column ? NSImage(named: name) : nil, in: table.tableColumns[i])
                }
                shown = given
                table.reloadData()
            } else {
                sort()
            }
        }

        /// The rows that hold what is chosen, the table's selection (and, where that changed,
        /// brought into view) — set as the state says, so it runs nothing.
        func mark(reveal: Bool = false) {
            guard let table, let chosen else { return }
            let rows = IndexSet(shown.indices.filter { chosen.contains(shown[$0]) })
            if rows != table.selectedRowIndexes {
                marking = true
                table.selectRowIndexes(rows, byExtendingSelection: false)
                marking = false
            }
            if reveal, let first = rows.first { table.scrollRowToVisible(first) }
        }

        /// A row the reader selected, in a table that holds a choice: its object selected,
        /// as a click on it selects it (a selection made because the state says so, or of
        /// what is chosen already, runs nothing). Nothing selected is what is chosen again.
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !marking, let table, let chosen, let ctx else { return }
            let row = table.selectedRow
            guard row >= 0 else { return mark() }
            guard !chosen.contains(shown[row]), let object = object(row) else { return }
            let given = ctx.given
            Task { await ctx.session.gesture("select", on: object, given: given) }
        }

        /// The columns as wide as they are worked out to be (not while a reader drags one).
        func size(_ widths: [CGFloat]) {
            guard let table, table.headerView?.resizedColumn ?? -1 < 0 else { return }
            sizing = true
            var changed = false
            defer {
                sizing = false
                // (a row is as tall as its cells wrap: asked again where a column changed)
                if changed { table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows)) }
            }
            for column in table.tableColumns {
                if let at = Int(column.identifier.rawValue.dropFirst()), let width = widths[safe: at], abs(column.width - width) > 0.5 {
                    column.width = width
                    changed = true
                }
            }
        }

        /// A column a reader made wider or narrower: so it stays, for tables of these columns.
        func tableViewColumnDidResize(_ notification: Notification) {
            guard !sizing, let table, table.headerView?.resizedColumn ?? -1 >= 0,
                let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn
            else { return }
            Remembered.set(column.width, of: column.title, in: names)
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard let ctx, let row = shown[safe: row] else { return 22 }
            let widths = names.indices.map { i in
                tableView.tableColumns.first { $0.identifier.rawValue == "c\(i)" }?.width ?? 100
            }
            return MacTable.height(of: row, widths, ctx: ctx)
        }

        /// A heading clicked in a table the document sorts: that column's gadget.
        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            guard let order, let ctx, let at = Int(tableColumn.identifier.rawValue.dropFirst()), let head = order.head(at) else { return }
            ctx.activate(head)
        }

        /// The rows in the order the table's sort says, else as given.
        private func sort() {
            guard let table else { return }
            if let d = table.sortDescriptors.first, let key = d.key, let i = Int(key) {
                shown = TableOrder.sorted(given, by: TableOrder.Local(column: i, ascending: d.ascending))
            } else {
                shown = given
            }
            table.reloadData()
            // (the selection is of rows by place: what is chosen is where the sort put it)
            mark()
        }

        /// What a cell says, to sort and type-select by.
        static func text(_ cell: JSON?) -> String { TableOrder.text(cell) }

        /// A row's object: its first cell that presents one.
        func object(_ row: Int) -> JSON? {
            guard shown.indices.contains(row) else { return nil }
            return shown[row].array?.first(where: \.isPresentation)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, let ctx, let i = Int(tableColumn.identifier.rawValue.dropFirst()) else { return nil }
            let cell = shown[row].array?[safe: i] ?? .string("")
            let id = NSUserInterfaceItemIdentifier("cell")
            let view = (tableView.makeView(withIdentifier: id, owner: nil) as? HostedCell) ?? HostedCell(id: id)
            view.show(Cell(cell: cell, ctx: ctx).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading))
            return view
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { sort() }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            guard tableColumn == tableView.tableColumns.first else { return nil }
            return Self.text(shown[row].array?.first)
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard let object = object(row) else { return nil }
            ctx?.session.dragBegan(object)
            let item = NSPasteboardItem()
            item.setString(object.serialized, forType: presentationPasteboardType)
            item.setString(object.presentationTitle, forType: .string)
            return item
        }

        /// A row opened: its object selected, as a click on it selects it.
        @objc func open(_ sender: Any?) {
            guard let table, let ctx, let object = object(table.clickedRow >= 0 ? table.clickedRow : table.selectedRow) else { return }
            let given = ctx.given
            Task { await ctx.session.gesture("select", on: object, given: given) }
        }
    }
}

/// An `NSTableView` that opens a row on Return, as a double-click does.
final class OpenTable: NSTableView {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0, let action = doubleAction {
            NSApp.sendAction(action, to: target, from: self)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// A table cell that holds a SwiftUI view, kept when the table reuses the cell.
final class HostedCell: NSTableCellView {
    private var host: NSHostingView<AnyView>?

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(_ view: some View) {
        if let host {
            host.rootView = AnyView(view)
        } else {
            let h = NSHostingView(rootView: AnyView(view))
            h.translatesAutoresizingMaskIntoConstraints = false
            addSubview(h)
            NSLayoutConstraint.activate([
                h.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                h.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
                h.topAnchor.constraint(equalTo: topAnchor, constant: 3),
                h.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            ])
            host = h
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
#endif

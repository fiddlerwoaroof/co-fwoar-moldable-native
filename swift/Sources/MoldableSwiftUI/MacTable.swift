#if os(macOS)
import AppKit
import MoldableCore
import SwiftUI
import UniformTypeIdentifiers

// A table pane on the Mac, drawn by AppKit's table: its columns made from the pane,
// sortable, resizable and remembered (per set of columns); each cell the same
// presentation as anywhere else (a hosting view, reused), so a click or a menu on an
// object goes through the one command loop; type-select on the first column; a row
// opened (double-click, Return) is its object selected; a row dragged is its object,
// on the pasteboard as a presentation and as text. Elsewhere `TablePane` draws it.

/// The pasteboard's kind for an object of the framework, as JSON (its presentation):
/// what a row or a presentation dragged carries, and what a drop gives its command.
public let presentationPasteboardType = NSPasteboard.PasteboardType(UTType.moldablePresentation.identifier)

struct MacTable: NSViewRepresentable {
    let columns: [JSON]
    let rows: [JSON]
    let ctx: PaneContext

    /// How tall the table is drawn in a page: its rows, up to a screenful, then it
    /// scrolls on its own.
    static func height(rows: Int) -> CGFloat { min(CGFloat(rows) * 24 + 30, 520) }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = OpenTable()
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.usesAutomaticRowHeights = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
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
        context.coordinator.update(columns: columns.map(\.text), rows: rows, ctx: ctx)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var table: OpenTable?
        var names: [String] = []
        var given: [JSON] = []
        var shown: [JSON] = []
        var ctx: PaneContext?

        func update(columns: [String], rows: [JSON], ctx: PaneContext) {
            self.ctx = ctx
            guard let table else { return }
            if columns != names {
                names = columns
                for c in table.tableColumns { table.removeTableColumn(c) }
                for (i, name) in columns.enumerated() {
                    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c\(i)"))
                    column.title = name
                    column.minWidth = 60
                    column.sortDescriptorPrototype = NSSortDescriptor(key: "\(i)", ascending: true)
                    table.addTableColumn(column)
                }
                // each set of columns remembers its widths and order
                table.autosaveName = "moldable-table:" + columns.joined(separator: "\u{1F}")
                table.autosaveTableColumns = true
            }
            given = rows
            sort()
        }

        /// The rows in the order the table's sort says, else as given.
        private func sort() {
            guard let table else { return }
            if let d = table.sortDescriptors.first, let key = d.key, let i = Int(key) {
                shown = given.sorted { a, b in
                    let x = Self.text(a.array?[safe: i]), y = Self.text(b.array?[safe: i])
                    let order = x.localizedStandardCompare(y)
                    return d.ascending ? order == .orderedAscending : order == .orderedDescending
                }
            } else {
                shown = given
            }
            table.reloadData()
        }

        /// What a cell says, to sort and type-select by.
        static func text(_ cell: JSON?) -> String {
            guard let cell else { return "" }
            return cell.isPresentation ? cell.presentationTitle : cell.text
        }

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

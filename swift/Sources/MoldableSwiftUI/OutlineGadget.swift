#if os(macOS)
import AppKit
import MoldableCore

/// An `outline` gadget (a tree to choose a row of) as the Mac draws one: a source list,
/// each row its symbol, its title and what is said beside it. Choosing a row gives its id
/// to the gadget's command (`choose`); the row chosen is the gadget's "value". A row that
/// says what it holds ("drag") can be dragged, and while something is, the gadget's
/// "drops" are the places it may be let go in this list — onto a row, or between its
/// children — each with the command that letting go there runs (`dropped`). Double-click a
/// row, or press Return on it, and its own command ("activate") is run.
@MainActor
final class OutlineGadgetController: NSViewController {
    /// A row of the gadget ("rows", nested).
    final class Row {
        let id: String
        let title: String
        let detail: String
        let symbol: String
        let drag: JSON?
        let activate: JSON?
        /// Whether it is shown closed when it is first shown.
        let startsClosed: Bool
        let children: [Row]

        init(_ json: JSON) {
            id = json["id"]?.string ?? ""
            title = json["title"]?.string ?? ""
            detail = json["detail"]?.string ?? ""
            symbol = json["symbol"]?.string ?? "square.dashed"
            drag = json["drag"].flatMap { $0.isNull ? nil : $0 }
            activate = json["activate"]?.array.map(JSON.array)
            startsClosed = json["closed"]?.bool == true
            children = (json["children"]?.array ?? []).map(Row.init)
        }
    }

    let outlineView = NSOutlineView()
    /// What it is called, to accessibility.
    var label = "Outline" { didSet { outlineView.setAccessibilityLabel(label) } }
    var choose: (String) -> Void = { _ in }
    /// A row taken hold of, with what it holds; let go of, wherever that was.
    var began: (JSON) -> Void = { _ in }
    var ended: () -> Void = {}
    /// Let go of at one of the gadget's "drops": its command.
    var dropped: (JSON) -> Void = { _ in }
    /// A row's own command, run.
    var activated: (JSON) -> Void = { _ in }
    private let scrollView = NSScrollView()
    private var spec: JSON = .null
    private var rows: [Row] = []
    private var closed: Set<String> = []
    /// The rows that have been shown, open or closed as they were then.
    private var seen: Set<String> = []
    private var updating = false

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowSizeStyle = .default
        outlineView.setAccessibilityLabel(label)
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.registerForDraggedTypes([.moldableHeld])
        outlineView.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        outlineView.draggingDestinationFeedbackStyle = .sourceList
        outlineView.target = self
        outlineView.doubleAction = #selector(activateClicked)
        scrollView.documentView = outlineView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        view = scrollView
    }

    func apply(_ gadget: JSON) {
        loadViewIfNeeded()
        guard gadget != spec else { return }
        let sameRows = gadget["rows"] == spec["rows"]
        spec = gadget
        updating = true
        defer { updating = false }
        if !sameRows {
            rows = (gadget["rows"]?.array ?? []).map(Row.init)
            outlineView.reloadData()
            for row in rows { open(row) }
        }
        showChosen()
    }

    private func open(_ row: Row) {
        if seen.insert(row.id).inserted, row.startsClosed { closed.insert(row.id) }
        guard !row.children.isEmpty, !closed.contains(row.id) else { return }
        outlineView.expandItem(row)
        for child in row.children { open(child) }
    }

    /// The gadget's value chosen in the list, what holds it opened.
    private func showChosen() {
        guard let value = spec["value"]?.string, let path = path(to: value, in: rows) else {
            outlineView.deselectAll(nil)
            return
        }
        for row in path.dropLast() { outlineView.expandItem(row) }
        let at = outlineView.row(forItem: path.last)
        guard at >= 0, outlineView.selectedRow != at else { return }
        outlineView.selectRowIndexes(IndexSet(integer: at), byExtendingSelection: false)
        outlineView.scrollRowToVisible(at)
    }

    @objc private func activateClicked() {
        if let row = outlineView.item(atRow: outlineView.clickedRow) as? Row, let command = row.activate { activated(command) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76,  // Return, Enter
            let row = outlineView.item(atRow: outlineView.selectedRow) as? Row, let command = row.activate
        {
            activated(command)
        } else {
            super.keyDown(with: event)
        }
    }

    /// The gadget's place for a drop the list proposes — onto `item`, or at `index` among its
    /// children — or nil where nothing may be let go there.
    func place(onto item: Any?, at index: Int) -> JSON? {
        guard let row = item as? Row else { return nil }
        return (spec["drops"]?.array ?? []).first { drop in
            drop["parent"]?.string == row.id
                && (index == NSOutlineViewDropOnItemIndex ? drop["index"]?.isNull ?? true : drop["index"]?.number == Double(index))
        }
    }

    private func path(to id: String, in rows: [Row]) -> [Row]? {
        for row in rows {
            if row.id == id { return [row] }
            if let rest = path(to: id, in: row.children) { return [row] + rest }
        }
        return nil
    }
}

extension OutlineGadgetController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Row)?.children.count ?? rows.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Row)?.children[index] ?? rows[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Row)?.children.isEmpty == false
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let row = item as? Row else { return nil }
        let id = NSUserInterfaceItemIdentifier("outline.row")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? OutlineCell ?? OutlineCell(id)
        cell.imageView?.image = NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil)
        cell.textField?.stringValue = row.title
        cell.detail.stringValue = row.detail
        cell.toolTip = row.detail.isEmpty ? nil : "\(row.title): \(row.detail)"
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let held = (item as? Row)?.drag else { return nil }
        let writer = NSPasteboardItem()
        writer.setString(held.serialized, forType: .moldableHeld)
        return writer
    }

    func outlineView(
        _ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
        forItems draggedItems: [Any]
    ) {
        if let held = (draggedItems.first as? Row)?.drag { began(held) }
    }

    func outlineView(
        _ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        ended()
    }

    func outlineView(
        _ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int
    ) -> NSDragOperation {
        guard place(onto: item, at: index) != nil else { return [] }
        return (info.draggingSource as? NSOutlineView) === outlineView ? .move : .copy
    }

    func outlineView(
        _ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int
    ) -> Bool {
        guard let command = place(onto: item, at: index)?["command"] else { return false }
        dropped(command)
        return true
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !updating else { return }
        guard let row = outlineView.item(atRow: outlineView.selectedRow) as? Row else {
            // (a click beside the rows: what is chosen stays chosen)
            updating = true
            showChosen()
            updating = false
            return
        }
        if row.id != spec["value"]?.string { choose(row.id) }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if !updating, let row = notification.userInfo?["NSObject"] as? Row { closed.insert(row.id) }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        if !updating, let row = notification.userInfo?["NSObject"] as? Row { closed.remove(row.id) }
    }
}

extension NSPasteboard.PasteboardType {
    /// What a gadget's row holds while it is dragged (its "drag", as JSON): something of this
    /// application's, dragged within it.
    static let moldableHeld = NSPasteboard.PasteboardType("co.fwoar.moldable.held")
}

/// A row: its symbol, its title, and what is said beside it, which gives way first.
private final class OutlineCell: NSTableCellView {
    let detail = NSTextField(labelWithString: "")

    init(_ id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        let (image, title) = (NSImageView(), NSTextField(labelWithString: ""))
        (imageView, textField) = (image, title)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detail.lineBreakMode = .byTruncatingTail
        detail.textColor = .secondaryLabelColor
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [image, title, detail])
        row.spacing = 6
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 18),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    /// (A cell tells only the controls directly in it that its row is chosen.)
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            for part in [textField, detail] { part?.cell?.backgroundStyle = backgroundStyle }
            imageView?.cell?.backgroundStyle = backgroundStyle
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}
#endif

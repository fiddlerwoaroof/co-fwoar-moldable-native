#if os(macOS)
import AppKit
import MoldableCore
import SwiftUI

// The sidebar on macOS following Apple's Human Interface Guidelines:
// - Optional native `NSSearchField` pinned below the window's traffic lights (`⌥⌘F`),
//   filtering into a "Search Results" outline section without shifting layout
// - AppKit's `.sourceList` `NSOutlineView` with genuine `NSTableCellView` rows
//   (`imageView` + `textField`), giving automatic selected-row vibrancy and white text
//   inversion on macOS accent pills.

private final class PaneGroupNode {
    let index: Int
    var panes: [JSON]
    init(index: Int, panes: [JSON]) {
        self.index = index
        self.panes = panes
    }
}

private final class SectionGroupNode {
    let title: String
    let children: [AnyObject]
    init(title: String, children: [AnyObject]) {
        self.title = title
        self.children = children
    }
}

private final class LeafItemNode {
    let item: SidebarItem
    init(item: SidebarItem) { self.item = item }
}

private final class SearchHitNode {
    let hit: SidebarSearchHit
    init(hit: SidebarSearchHit) { self.hit = hit }
}

private final class StatusNode {
    let message: String
    init(message: String) { self.message = message }
}

@MainActor
final class MacSidebarController: NSViewController {
    let scrollView = NSScrollView()
    let outlineView = NSOutlineView()
    let searchField = NSSearchField()
    private var containerView: SidebarContainerView!
    private var catalogNodes: [AnyObject] = []
    private var activeNodes: [AnyObject] = []
    private var paneHosts: [Int: NSHostingController<AnyView>] = [:]
    private(set) var paneHeights: [Int: CGFloat] = [:]
    private var dirtyPaneIndices: Set<Int> = []
    private var searchSpec: SidebarSearch?
    private var searchTask: Task<Void, Never>?
    private var activeQuery = ""
    private var lastBlocks: [SidebarBlock]?
    private var closed: Set<String> = []
    private var currentShown: String?
    private var updatingSelection = false
    private var reloadingOutline = false
    private var positionedInitialTop = false
    private var pick: (@MainActor (String) -> Void)?
    private var ctx: PaneContext?

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowSizeStyle = .default
        outlineView.usesAutomaticRowHeights = false
        outlineView.floatsGroupRows = false
        outlineView.allowsMultipleSelection = false
        outlineView.dataSource = self
        outlineView.delegate = self

        scrollView.documentView = outlineView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false

        searchField.sendsSearchStringImmediately = false
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(submitSearch(_:))

        containerView = SidebarContainerView(searchField: searchField, scrollView: scrollView)
        self.view = containerView
    }

    func apply(config: ShellConfiguration) {
        loadViewIfNeeded()
        let blocks = config.sidebar ?? []
        let ctx = config.ctx
        self.ctx = ctx
        self.pick = config.pick
        self.currentShown = config.shown
        syncSearchField(spec: config.sidebarSearch)

        if lastBlocks != blocks {
            lastBlocks = blocks
            updatePaneHosts(blocks: blocks, ctx: ctx)
            rebuildCatalogNodes(blocks: blocks)
            if activeQuery.isEmpty { showNodes(catalogNodes, expandCatalog: true) }
        } else {
            refreshPaneHosts(blocks: blocks, ctx: ctx)
        }
        if activeQuery.isEmpty {
            syncSelection(shown: config.shown)
        }
    }

    func focusSearch() {
        guard searchSpec != nil else { return }
        view.window?.makeFirstResponder(searchField)
    }

    private func syncSearchField(spec: SidebarSearch?) {
        searchSpec = spec
        containerView.setShowsSearch(spec != nil)
        if let spec, searchField.placeholderString != spec.placeholder {
            searchField.placeholderString = spec.placeholder
        }
        if spec == nil, !activeQuery.isEmpty {
            activeQuery = ""
            searchField.stringValue = ""
            showNodes(catalogNodes, expandCatalog: true)
        }
    }

    private func rebuildCatalogNodes(blocks: [SidebarBlock]) {
        var next: [AnyObject] = []
        for (idx, block) in blocks.enumerated() {
            switch block {
            case .panes(let panes):
                next.append(PaneGroupNode(index: idx, panes: panes))
            case .sections(let sections):
                for section in sections {
                    let leaves: [AnyObject] = section.items.map(LeafItemNode.init(item:))
                    if section.title.isEmpty {
                        next.append(contentsOf: leaves)
                    } else {
                        next.append(SectionGroupNode(title: section.title, children: leaves))
                    }
                }
            }
        }
        catalogNodes = next
    }

    fileprivate func showNodes(_ nodes: [AnyObject], expandCatalog: Bool) {
        activeNodes = nodes
        reloadingOutline = true
        outlineView.reloadData()
        for node in activeNodes {
            if let group = node as? SectionGroupNode {
                if !expandCatalog || !closed.contains(group.title) {
                    outlineView.expandItem(group)
                }
            }
        }
        reloadingOutline = false
        if !activeNodes.isEmpty, !positionedInitialTop {
            positionedInitialTop = true
            containerView.scrollToTopInset()
        }
    }

    func syncSelection(shown: String?) {
        currentShown = shown
        updatingSelection = true
        defer { updatingSelection = false }
        guard let shown else {
            outlineView.deselectAll(nil)
            return
        }
        for row in 0..<outlineView.numberOfRows {
            if let leaf = outlineView.item(atRow: row) as? LeafItemNode, leaf.item.address == shown {
                if outlineView.selectedRowIndexes != IndexSet(integer: row) {
                    outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                return
            }
        }
        outlineView.deselectAll(nil)
    }

    func paneHeightChanged(index: Int, height: CGFloat) {
        guard height > 0, abs((paneHeights[index] ?? 0) - height) > 0.5 else { return }
        paneHeights[index] = height
        guard !reloadingOutline else { return }
        let shouldSchedule = dirtyPaneIndices.isEmpty
        dirtyPaneIndices.insert(index)
        guard shouldSchedule else { return }
        DispatchQueue.main.async { [weak self] in self?.flushDirtyPaneHeights() }
    }

    func flushDirtyPaneHeights() {
        guard !dirtyPaneIndices.isEmpty else { return }
        let changed = dirtyPaneIndices
        dirtyPaneIndices.removeAll()
        var rows = IndexSet()
        for row in 0..<outlineView.numberOfRows {
            if let node = outlineView.item(atRow: row) as? PaneGroupNode, changed.contains(node.index) {
                rows.insert(row)
            }
        }
        if !rows.isEmpty { outlineView.noteHeightOfRows(withIndexesChanged: rows) }
    }

    private func updatePaneHosts(blocks: [SidebarBlock], ctx: PaneContext) {
        var keep: Set<Int> = []
        let measureWidth = max(200, (scrollView.bounds.width > 0 ? scrollView.bounds.width : 260) - 28)
        for (idx, block) in blocks.enumerated() {
            guard case .panes(let panes) = block else { continue }
            keep.insert(idx)
            let root = AnyView(
                SidebarPanesStack(panes: panes, ctx: ctx) { [weak self] h in self?.paneHeightChanged(index: idx, height: h) })
            if let existing = paneHosts[idx] {
                existing.rootView = root
            } else {
                let host = NSHostingController(rootView: root)
                host.sizingOptions = []
                paneHeights[idx] = max(44, ceil(host.sizeThatFits(in: NSSize(width: measureWidth, height: 10_000)).height))
                addChild(host)
                paneHosts[idx] = host
            }
        }
        for stale in Set(paneHosts.keys).subtracting(keep) {
            paneHeights.removeValue(forKey: stale)
            if let host = paneHosts.removeValue(forKey: stale) {
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
        }
    }

    private func refreshPaneHosts(blocks: [SidebarBlock], ctx: PaneContext) {
        for (idx, block) in blocks.enumerated() {
            if case .panes(let panes) = block, let host = paneHosts[idx] {
                host.rootView = AnyView(
                    SidebarPanesStack(panes: panes, ctx: ctx) { [weak self] h in self?.paneHeightChanged(index: idx, height: h) })
            }
        }
    }
}

extension MacSidebarController: NSSearchFieldDelegate {
    @objc fileprivate func submitSearch(_ sender: NSSearchField) {
        handleQueryChange(sender.stringValue, immediate: true)
    }

    func controlTextDidChange(_ obj: Notification) {
        handleQueryChange(searchField.stringValue, immediate: false)
    }

    private func handleQueryChange(_ raw: String, immediate: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != activeQuery || immediate else { return }
        activeQuery = trimmed
        searchTask?.cancel()
        guard !trimmed.isEmpty else {
            showNodes(catalogNodes, expandCatalog: true)
            syncSelection(shown: currentShown)
            return
        }
        guard let spec = searchSpec, let ctx else { return }
        searchTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(220))
                if Task.isCancelled { return }
            }
            self?.showNodes(
                [SectionGroupNode(title: "Search Results", children: [StatusNode(message: "Searching…")])], expandCatalog: false)
            do {
                let hits = try await spec.run(trimmed, ctx)
                if Task.isCancelled { return }
                let rows: [AnyObject] =
                    hits.isEmpty
                    ? [StatusNode(message: "No results for “\(trimmed)”")]
                    : hits.map(SearchHitNode.init(hit:))
                self?.showNodes([SectionGroupNode(title: "Search Results", children: rows)], expandCatalog: false)
            } catch {
                if Task.isCancelled { return }
                self?.showNodes(
                    [SectionGroupNode(title: "Search Results", children: [StatusNode(message: plainly(error))])], expandCatalog: false)
            }
        }
    }
}

extension MacSidebarController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return activeNodes.count }
        if let section = item as? SectionGroupNode { return section.children.count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let section = item as? SectionGroupNode else { return activeNodes[index] }
        return section.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is SectionGroupNode }
    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SectionGroupNode }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is LeafItemNode || item is SearchHitNode
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if let paneNode = item as? PaneGroupNode { return max(44, (paneHeights[paneNode.index] ?? 120) + 8) }
        if let leaf = item as? LeafItemNode, let sub = leaf.item.subtitle, !sub.isEmpty { return 38 }
        if let hit = item as? SearchHitNode, let sub = hit.hit.subtitle, !sub.isEmpty { return 38 }
        return 26
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let paneNode = item as? PaneGroupNode {
            let id = NSUserInterfaceItemIdentifier("pane-\(paneNode.index)")
            let cell = (outlineView.makeView(withIdentifier: id, owner: nil) as? PaneOutlineCell) ?? PaneOutlineCell(id: id)
            if let host = paneHosts[paneNode.index] { cell.attach(hostView: host.view) }
            return cell
        }
        if let section = item as? SectionGroupNode {
            let id = NSUserInterfaceItemIdentifier("section")
            let cell =
                (outlineView.makeView(withIdentifier: id, owner: nil) as? SourceListRowCell)
                ?? SourceListRowCell(id: id, isHeader: true)
            cell.configureHeader(section.title)
            return cell
        }
        if let status = item as? StatusNode {
            let id = NSUserInterfaceItemIdentifier("status")
            let cell =
                (outlineView.makeView(withIdentifier: id, owner: nil) as? SourceListRowCell)
                ?? SourceListRowCell(id: id, isHeader: false)
            cell.configureStatus(status.message)
            return cell
        }
        if let leaf = item as? LeafItemNode {
            let id = NSUserInterfaceItemIdentifier("leaf")
            let cell =
                (outlineView.makeView(withIdentifier: id, owner: nil) as? SourceListRowCell)
                ?? SourceListRowCell(id: id, isHeader: false)
            cell.configure(title: leaf.item.platformAttributedTitle(), subtitle: leaf.item.subtitle, symbol: leaf.item.systemImage)
            return cell
        }
        if let hitNode = item as? SearchHitNode {
            let id = NSUserInterfaceItemIdentifier("hit")
            let cell =
                (outlineView.makeView(withIdentifier: id, owner: nil) as? SourceListRowCell)
                ?? SourceListRowCell(id: id, isHeader: false)
            let attr = NSAttributedString(string: hitNode.hit.title, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
            cell.configure(title: attr, subtitle: hitNode.hit.subtitle, symbol: "doc.text")
            return cell
        }
        return nil
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !updatingSelection else { return }
        let row = outlineView.selectedRow
        guard row >= 0 else { return }
        if let leaf = outlineView.item(atRow: row) as? LeafItemNode, leaf.item.address != currentShown {
            pick?(leaf.item.address)
        } else if let hitNode = outlineView.item(atRow: row) as? SearchHitNode {
            pick?(hitNode.hit.address)
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !reloadingOutline, activeQuery.isEmpty,
            let group = notification.userInfo?["NSObject"] as? SectionGroupNode
        else { return }
        closed.insert(group.title)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !reloadingOutline, activeQuery.isEmpty,
            let group = notification.userInfo?["NSObject"] as? SectionGroupNode
        else { return }
        closed.remove(group.title)
    }
}
#endif

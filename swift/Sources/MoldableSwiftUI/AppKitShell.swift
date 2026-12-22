#if os(macOS)
import AppKit
import MoldableCore
import SwiftUI

// The window's shell on macOS following Apple's Human Interface Guidelines:
// - `NSSplitViewController` with `.sourceList` sidebar, main column, and `.inspector` rail
// - Unified `NSToolbar` linked to the split view via `NSTrackingSeparatorToolbarItem`, with
//   `isNavigational = true` placing Back/Forward to the left of `window.title` + `subtitle`
// - `contentLayoutRect` KVO keeping all columns aligned cleanly below the toolbar.

struct NativeShellHost: NSViewControllerRepresentable {
    let config: ShellConfiguration

    func makeNSViewController(context: Context) -> MacSplitController {
        let split = MacSplitController()
        split.apply(config)
        return split
    }

    func updateNSViewController(_ split: MacSplitController, context: Context) {
        split.apply(config)
    }
}

@MainActor
struct BoundShortcut {
    let shortcut: BarShortcut
    let title: String
    let action: @MainActor () -> Void
}

@MainActor
final class MacSplitController: NSSplitViewController {
    let sidebarController = MacSidebarController()
    let detailColumn = SafeColumnController()
    let inspectorColumn = SafeColumnController()
    private lazy var sidebarItem: NSSplitViewItem = {
        let item = NSSplitViewItem(sidebarWithViewController: sidebarController)
        item.minimumThickness = 220
        item.maximumThickness = 400
        item.canCollapse = true
        return item
    }()
    private lazy var detailItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: detailColumn)
        item.minimumThickness = 360
        return item
    }()
    private lazy var inspectorItem: NSSplitViewItem = {
        let item = NSSplitViewItem(inspectorWithViewController: inspectorColumn)
        item.minimumThickness = 220
        item.maximumThickness = 360
        item.canCollapse = true
        return item
    }()
    private let toolbarBridge = MacToolbarBridge()
    private let windowWatcher = WindowWatcher()
    private var sideShown = true
    private var didSetInitialSidebarWidth = false
    private var lastConfig: ShellConfiguration?

    override func viewDidLoad() {
        super.viewDidLoad()
        toolbarBridge.splitView = splitView
        addSplitViewItem(detailItem)
        windowWatcher.onWindowChange = { [weak self] window in
            self?.attachToolbar(to: window)
            self?.hearKeys(in: window)
        }
        windowWatcher.shortcuts = { [weak self] in self?.allShortcuts() ?? [] }
        windowWatcher.frame = .zero
        view.addSubview(windowWatcher)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if !didSetInitialSidebarWidth,
            splitViewItems.first === sidebarItem,
            !sidebarItem.isCollapsed,
            view.bounds.width >= 640
        {
            didSetInitialSidebarWidth = true
            splitView.setPosition(250, ofDividerAt: 0)
        }
    }

    func apply(_ config: ShellConfiguration) {
        loadViewIfNeeded()
        lastConfig = config
        syncSplitItems(hasSidebar: config.hasSidebar, hasSide: config.side != nil)
        if config.hasSidebar {
            sidebarController.apply(config: config)
        }
        detailColumn.setRootView(config.detail)
        if let side = config.side {
            inspectorColumn.setRootView(AnyView(SideRailScroll(pane: side, ctx: config.ctx)))
            inspectorItem.isCollapsed = !sideShown
        }
        syncWindowAndToolbar(config)
    }

    private func syncSplitItems(hasSidebar: Bool, hasSide: Bool) {
        let sidebarPresent = splitViewItems.contains(sidebarItem)
        if hasSidebar, !sidebarPresent {
            insertSplitViewItem(sidebarItem, at: 0)
        } else if !hasSidebar, sidebarPresent {
            removeSplitViewItem(sidebarItem)
        }
        let inspectorPresent = splitViewItems.contains(inspectorItem)
        if hasSide, !inspectorPresent {
            addSplitViewItem(inspectorItem)
        } else if !hasSide, inspectorPresent {
            removeSplitViewItem(inspectorItem)
        }
    }

    private func syncWindowAndToolbar(_ config: ShellConfiguration) {
        var items = config.bar(false)
        if config.side != nil {
            items.append(
                .button(
                    id: "__moldable.side",
                    title: "On this page",
                    systemImage: "sidebar.right",
                    help: sideShown ? "Hide what is on this page" : "Show what is on this page",
                    placement: .primary
                ) { [weak self] in self?.toggleSide() }
            )
        }
        toolbarBridge.update(items: items, hasSidebar: config.hasSidebar)
        if let window = view.window {
            if window.title != config.title { window.title = config.title }
            if window.subtitle != config.subtitle { window.subtitle = config.subtitle }
            if window.toolbar !== toolbarBridge.toolbar {
                window.toolbar = toolbarBridge.toolbar
                window.toolbarStyle = .unified
                refreshColumnInsets()
            }
        }
    }

    private func attachToolbar(to window: NSWindow?) {
        guard let window, let config = lastConfig else { return }
        window.title = config.title
        window.subtitle = config.subtitle
        window.toolbar = toolbarBridge.toolbar
        window.toolbarStyle = .unified
        refreshColumnInsets()
    }

    private func refreshColumnInsets() {
        detailColumn.syncTopInset()
        inspectorColumn.syncTopInset()
        (sidebarController.view as? SidebarContainerView)?.syncTopInset()
    }

    private func toggleSide() {
        guard lastConfig?.side != nil else { return }
        sideShown.toggle()
        inspectorItem.animator().isCollapsed = !sideShown
        if let config = lastConfig { syncWindowAndToolbar(config) }
    }

    private var keyMonitor: Any?

    /// A key pressed in this window with no modifier, while nothing is typed into: the
    /// command the table in force binds it to is run (`Session.press`), and the press is
    /// the platform's where it binds none. Which key runs what is the core's to say.
    private func hearKeys(in window: NSWindow?) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard window != nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.view.window, event.window === window,
                let session = self.lastConfig?.session,
                !KeyPress.isTyping(window.firstResponder),
                let key = KeyPress.name(of: event)
            else { return event }
            return session.press(key) ? nil : event
        }
    }

    private func allShortcuts() -> [BoundShortcut] {
        var list = toolbarBridge.activeShortcuts
        if lastConfig?.sidebarSearch != nil {
            list.append(
                BoundShortcut(shortcut: BarShortcut("f", modifiers: [.command, .option]), title: "Search Sidebar") { [weak self] in
                    guard let self else { return }
                    if self.sidebarItem.isCollapsed { self.sidebarItem.animator().isCollapsed = false }
                    self.sidebarController.focusSearch()
                }
            )
        }
        return list
    }
}

/// A key pressed, as the framework names it (co.fwoar.moldable.interact's `named-keys`, the
/// web's KeyboardEvent.key): the port's only part in what a key runs.
enum KeyPress {
    /// The name of a key pressed with no modifier — a character, or "Home", "End",
    /// "PageUp", "PageDown" — or nil where a modifier is held (a chord, the menu bar's).
    static func name(of event: NSEvent) -> String? {
        let held = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        guard held.isEmpty else { return nil }
        switch event.specialKey {
        case .home?: return "Home"
        case .end?: return "End"
        case .pageUp?: return "PageUp"
        case .pageDown?: return "PageDown"
        case nil:
            guard let chars = event.characters, chars.count == 1,
                let scalar = chars.unicodeScalars.first, !CharacterSet.controlCharacters.contains(scalar)
            else { return nil }
            return chars
        default: return nil
        }
    }

    /// Whether what has the keyboard is being typed into: a field, a text view that is
    /// edited (a key pressed there is its own).
    static func isTyping(_ responder: NSResponder?) -> Bool {
        if let text = responder as? NSTextView { return text.isEditable }
        return responder is NSTextField
    }
}

@MainActor
final class SafeColumnController: NSViewController {
    let host = NSHostingController(rootView: AnyView(EmptyView()))
    private var container: ToolbarSafeContainerView!

    override func loadView() {
        host.sizingOptions = []
        addChild(host)
        container = ToolbarSafeContainerView(wrapping: host.view)
        self.view = container
    }

    func setRootView(_ rootView: AnyView) {
        loadViewIfNeeded()
        host.rootView = rootView
    }

    func syncTopInset() {
        container?.updateTopInset()
    }
}

@MainActor
final class ToolbarSafeContainerView: NSView {
    private let child: NSView
    private var topConstraint: NSLayoutConstraint!
    private var observation: NSKeyValueObservation?

    init(wrapping child: NSView) {
        self.child = child
        super.init(frame: .zero)
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        topConstraint = child.topAnchor.constraint(equalTo: topAnchor)
        NSLayoutConstraint.activate([
            topConstraint,
            child.leadingAnchor.constraint(equalTo: leadingAnchor),
            child.trailingAnchor.constraint(equalTo: trailingAnchor),
            child.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observation = window?.observe(\.contentLayoutRect, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateTopInset() }
        }
        updateTopInset()
    }

    override func layout() {
        updateTopInset()
        super.layout()
    }

    func updateTopInset() {
        guard let window, bounds.height > 0 else { return }
        let rectInSelf = convert(window.contentLayoutRect, from: nil)
        let overlap = max(0, bounds.maxY - rectInSelf.maxY)
        if abs(topConstraint.constant - overlap) > 0.5 {
            topConstraint.constant = overlap
        }
    }
}

@MainActor
private final class WindowWatcher: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?
    var shortcuts: (() -> [BoundShortcut])?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
            let chars = event.charactersIgnoringModifiers?.lowercased(),
            let key = chars.first, chars.count == 1
        else { return super.performKeyEquivalent(with: event) }
        let mask = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function])
        for bound in shortcuts?() ?? [] where Character(bound.shortcut.key.lowercased()) == key {
            if bound.shortcut.nsFlags == mask {
                bound.action()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class MacToolbarBridge: NSObject, NSToolbarDelegate {
    private static let sidebarSeparatorID = NSToolbarItem.Identifier("moldable.sidebarSeparator")

    let toolbar: NSToolbar
    weak var splitView: NSSplitView?
    private var itemsByID: [NSToolbarItem.Identifier: BarItem] = [:]
    private var madeItems: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private var actions: [NSToolbarItem.Identifier: @MainActor () -> Void] = [:]
    private var menuActions: [Int: @MainActor () -> Void] = [:]
    private var currentOrder: [NSToolbarItem.Identifier] = []
    private(set) var activeShortcuts: [BoundShortcut] = []

    override init() {
        self.toolbar = NSToolbar(identifier: NSToolbar.Identifier("moldable.bar.\(UUID().uuidString)"))
        super.init()
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.delegate = self
    }

    func update(items: [BarItem], hasSidebar: Bool) {
        itemsByID.removeAll(keepingCapacity: true)
        actions.removeAll(keepingCapacity: true)
        menuActions.removeAll(keepingCapacity: true)
        activeShortcuts.removeAll(keepingCapacity: true)

        var order: [NSToolbarItem.Identifier] = []
        if hasSidebar {
            order.append(.toggleSidebar)
            order.append(Self.sidebarSeparatorID)
        }
        for item in items where item.placement == .navigation {
            let id = NSToolbarItem.Identifier(item.id)
            itemsByID[id] = item
            order.append(id)
            collectShortcuts(from: item)
        }
        order.append(.flexibleSpace)
        for item in items where item.placement != .navigation {
            let id = NSToolbarItem.Identifier(item.id)
            itemsByID[id] = item
            order.append(id)
            collectShortcuts(from: item)
        }
        if order != currentOrder {
            currentOrder = order
            while !toolbar.items.isEmpty { toolbar.removeItem(at: 0) }
            for (idx, id) in order.enumerated() {
                toolbar.insertItem(withItemIdentifier: id, at: idx)
            }
        }
        for (id, spec) in itemsByID {
            if let existing = madeItems[id] { configure(existing, with: spec, id: id) }
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { currentOrder }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { currentOrder }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if itemIdentifier == Self.sidebarSeparatorID, let splitView {
            return NSTrackingSeparatorToolbarItem(identifier: itemIdentifier, splitView: splitView, dividerIndex: 0)
        }
        guard let spec = itemsByID[itemIdentifier] else { return nil }
        let made: NSToolbarItem
        if case .menu = spec.role {
            made = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
        } else {
            made = NSToolbarItem(itemIdentifier: itemIdentifier)
        }
        made.isNavigational = (spec.placement == .navigation)
        madeItems[itemIdentifier] = made
        configure(made, with: spec, id: itemIdentifier)
        return made
    }

    private func configure(_ toolbarItem: NSToolbarItem, with spec: BarItem, id: NSToolbarItem.Identifier) {
        toolbarItem.label = spec.title
        toolbarItem.paletteLabel = spec.title
        toolbarItem.toolTip = spec.help ?? spec.title
        toolbarItem.isNavigational = (spec.placement == .navigation)
        let image = NSImage(systemSymbolName: spec.systemImage, accessibilityDescription: spec.title)
        switch spec.role {
        case .action(let run):
            actions[id] = run
            let button = (toolbarItem.view as? NSButton) ?? makeToolbarButton(id: id)
            button.image = image
            button.toolTip = spec.help ?? spec.title
            button.isEnabled = spec.enabled
            toolbarItem.view = button
            toolbarItem.isEnabled = spec.enabled
        case .menu(let entries):
            if let menuItem = toolbarItem as? NSMenuToolbarItem {
                menuItem.image = image
                menuItem.showsIndicator = true
                menuItem.isEnabled = spec.enabled
                menuItem.menu = buildMenu(title: spec.title, entries: entries)
            }
        case .ask(let ask):
            let view = (toolbarItem.view as? BarAskView) ?? BarAskView()
            view.show(ask, enabled: spec.enabled, help: spec.help)
            toolbarItem.view = view
            toolbarItem.isEnabled = true
        case .status:
            let field = (toolbarItem.view as? NSTextField) ?? NSTextField(labelWithString: spec.title)
            field.stringValue = spec.title
            field.textColor = .secondaryLabelColor
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            toolbarItem.view = field
            toolbarItem.isEnabled = false
        }
    }

    private func makeToolbarButton(id: NSToolbarItem.Identifier) -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(runToolbarButton(_:)))
        button.bezelStyle = .toolbar
        button.imagePosition = .imageOnly
        button.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
        return button
    }

    @objc private func runToolbarButton(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        actions[NSToolbarItem.Identifier(raw)]?()
    }

    private func buildMenu(title: String, entries: [BarMenuEntry]) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .divider:
                menu.addItem(.separator())
            case .button(let label, let symbol, let enabled, let key, let action):
                let tag = menuActions.count + 1
                menuActions[tag] = action
                let item = NSMenuItem(
                    title: label,
                    action: #selector(runMenuEntry(_:)),
                    keyEquivalent: key.map { String($0.key).lowercased() } ?? ""
                )
                if let key { item.keyEquivalentModifierMask = key.nsFlags }
                if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) }
                item.target = self
                item.tag = tag
                item.isEnabled = enabled
                menu.addItem(item)
            case .submenu(let label, let symbol, let subItems):
                let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) }
                item.submenu = buildMenu(title: label, entries: subItems)
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func runMenuEntry(_ sender: NSMenuItem) {
        menuActions[sender.tag]?()
    }

    private func collectShortcuts(from item: BarItem) {
        if item.enabled, let key = item.key, case .action(let run) = item.role {
            activeShortcuts.append(BoundShortcut(shortcut: key, title: item.title, action: run))
        }
        if item.enabled, case .menu(let entries) = item.role {
            collectMenuShortcuts(entries)
        }
    }

    private func collectMenuShortcuts(_ entries: [BarMenuEntry]) {
        for entry in entries {
            switch entry {
            case .button(let title, _, let enabled, let key, let action):
                if enabled, let key { activeShortcuts.append(BoundShortcut(shortcut: key, title: title, action: action)) }
            case .submenu(_, _, let sub):
                collectMenuShortcuts(sub)
            case .divider:
                break
            }
        }
    }
}

/// A request to a model in the window's toolbar (`BarItem.Role.ask`): the box, the model
/// picker, Ask — Return in the box sends it too. What was typed stays while the bar is
/// drawn again; it is cleared once sent.
@MainActor
final class BarAskView: NSStackView {
    private let field = NSTextField()
    private let models = NSPopUpButton(frame: .zero, pullsDown: false)
    private let button = NSButton(title: "Ask", target: nil, action: nil)
    private var spec: BarAsk?

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        field.placeholderString = ""
        field.target = self
        field.action = #selector(send)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(send)
        for part in [field, models, button] as [NSView] { addArrangedSubview(part) }
        setAccessibilityLabel("Ask a model for a change")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(_ ask: BarAsk, enabled: Bool, help: String?) {
        spec = ask
        field.placeholderString = ask.placeholder
        let ids = ask.models.map(\.id)
        if models.itemArray.compactMap({ $0.representedObject as? String }) != ids {
            let was = (models.selectedItem?.representedObject as? String) ?? ask.chosen
            models.removeAllItems()
            for model in ask.models {
                models.addItem(withTitle: model.label)
                models.lastItem?.representedObject = model.id
            }
            if let index = ids.firstIndex(where: { $0 == was }) { models.selectItem(at: index) }
        }
        field.isEnabled = enabled
        models.isEnabled = enabled && !ask.sending
        button.isEnabled = enabled && !ask.sending
        toolTip = help
    }

    @objc private func send() {
        guard let spec, button.isEnabled else { return }
        let request = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, let model = models.selectedItem?.representedObject as? String else { return }
        spec.send(request, model)
        field.stringValue = ""
    }
}

extension BarShortcut {
    var nsFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return flags
    }
}
#endif

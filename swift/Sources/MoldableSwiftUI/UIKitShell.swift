#if os(iOS)
import MoldableCore
import Observation
import SwiftUI
import UIKit

// The window's shell on iOS and iPadOS: UIKit's `UISplitViewController` (`.doubleColumn`),
// its sidebar a native `.sidebar` collection list (`UIKitSidebarController`), its detail
// a `UINavigationController` whose top bar, bottom bar, trailing regular-width inspector
// and compact "On this page" sheet are driven directly from `ShellConfiguration`.
//
// Compact navigation is strictly one-way from `Session.navigation` (`ShellNavigationGate`):
// popping back to the sidebar is owned solely by UIKit's navigation stack, and no redraw,
// scroll-heading update or layout pass ever calls `show(.secondary)` unless a new
// navigation began.

struct NativeShellHost: UIViewControllerRepresentable {
    let config: ShellConfiguration

    func makeUIViewController(context: Context) -> UIKitSplitController {
        let split = UIKitSplitController(initialNavigation: config.navigation)
        split.apply(config)
        return split
    }

    func updateUIViewController(_ split: UIKitSplitController, context: Context) {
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
final class UIKitSplitController: UISplitViewController, UISplitViewControllerDelegate {
    private let sidebarController = UIKitSidebarController()
    private let detailController = UIKitDetailController()
    private var gate: ShellNavigationGate
    private var lastConfig: ShellConfiguration?
    private var hadSidebar: Bool?

    init(initialNavigation: Int) {
        self.gate = ShellNavigationGate(initialNavigation: initialNavigation)
        super.init(style: .doubleColumn)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        minimumPrimaryColumnWidth = 220
        preferredPrimaryColumnWidth = 280
        maximumPrimaryColumnWidth = 400
        setViewController(sidebarController, for: .primary)
        setViewController(detailController, for: .secondary)
    }

    func apply(_ config: ShellConfiguration) {
        loadViewIfNeeded()
        lastConfig = config
        if hadSidebar != config.hasSidebar {
            hadSidebar = config.hasSidebar
            preferredDisplayMode = config.hasSidebar ? .oneBesideSecondary : .secondaryOnly
            presentsWithGesture = config.hasSidebar
            displayModeButtonVisibility = config.hasSidebar ? .automatic : .never
        }
        syncColumns(config)
        let advance = gate.shouldAdvanceToDetail(for: config.navigation)
        if advance, isCollapsed {
            show(.secondary)
        }
    }

    private func syncColumns(_ config: ShellConfiguration) {
        sidebarController.apply(config: config, isCollapsed: isCollapsed)
        detailController.apply(config: config, isCollapsed: isCollapsed, hasSidebar: config.hasSidebar)
    }

    func splitViewController(
        _ svc: UISplitViewController,
        topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column
    ) -> UISplitViewController.Column {
        guard let config = lastConfig else { return .secondary }
        if !config.hasSidebar { return .secondary }
        let openDetail = gate.shouldShowDetailOnMount(
            startsOnDetail: config.startsOnDetail,
            currentNavigation: config.navigation
        )
        if openDetail || config.startsOnDetail || gate.appliedNavigation > 0 {
            return .secondary
        }
        return .primary
    }

    func splitViewControllerDidCollapse(_ svc: UISplitViewController) {
        if let config = lastConfig { syncColumns(config) }
    }

    func splitViewControllerDidExpand(_ svc: UISplitViewController) {
        if let config = lastConfig { syncColumns(config) }
    }

    /// The keys the framework names (co.fwoar.moldable.interact's `named-keys`) as UIKit
    /// calls them: a press of one runs what the table in force binds it to
    /// (`Session.press`) — on an iPad with a keyboard, Home, End, Page Up and Page Down
    /// move the page. A field typed into keeps them (the system's behaviour comes first).
    private static let namedKeys: [(name: String, input: String)] = [
        ("Home", UIKeyCommand.inputHome), ("End", UIKeyCommand.inputEnd),
        ("PageUp", UIKeyCommand.inputPageUp), ("PageDown", UIKeyCommand.inputPageDown),
    ]

    override var keyCommands: [UIKeyCommand]? {
        let session = lastConfig?.session
        let keyed = Self.namedKeys.compactMap { key -> UIKeyCommand? in
            guard let name = session?.command(forKey: key.name) else { return nil }
            let doc = session?.commandTable?["commands"]?[name]?["doc"]?.string ?? name
            return UIKeyCommand(
                title: doc, action: #selector(pressKey(_:)), input: key.input, modifierFlags: [], propertyList: key.name)
        }
        return keyed
            + detailController.activeShortcuts.map { bound in
                let command = UIKeyCommand(
                    title: bound.title,
                    action: #selector(runKeyCommand(_:)),
                    input: String(bound.shortcut.key),
                    modifierFlags: bound.shortcut.uiFlags,
                    propertyList: bound.title
                )
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
    }

    @objc private func pressKey(_ sender: UIKeyCommand) {
        guard let key = sender.propertyList as? String else { return }
        lastConfig?.session.press(key)
    }

    @objc private func runKeyCommand(_ sender: UIKeyCommand) {
        guard let title = sender.propertyList as? String else { return }
        detailController.activeShortcuts.first { $0.title == title }?.action()
    }
}

@MainActor
final class UIKitDetailController: UIViewController, UISheetPresentationControllerDelegate {
    private let pageHost = UIHostingController(rootView: AnyView(EmptyView()))
    private let inspectorHost = UIHostingController(rootView: AnyView(EmptyView()))
    private let inspectorDivider = UIView()
    private var pageTrailingToEdge: NSLayoutConstraint!
    private var pageTrailingToInspector: NSLayoutConstraint!
    private var sideShownRegular = true
    private var sideShownCompact = false
    private var compactSideNav: UINavigationController?
    private var compactSideHost: UIHostingController<AnyView>?
    private var lastPointings = 0
    private var lastSideNavigation = 0
    private var sideObservationToken = 0
    private let barBuilder = UIKitBarBuilder()
    var activeShortcuts: [BoundShortcut] { barBuilder.activeShortcuts }
    private var lastConfig: ShellConfiguration?
    private var isCollapsedSplit = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftItemsSupplementBackButton = true
        setUpSubviews()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden((toolbarItems ?? []).isEmpty, animated: animated)
    }

    private func setUpSubviews() {
        addChild(pageHost)
        pageHost.view.translatesAutoresizingMaskIntoConstraints = false
        pageHost.view.backgroundColor = .clear
        view.addSubview(pageHost.view)
        pageHost.didMove(toParent: self)

        inspectorDivider.translatesAutoresizingMaskIntoConstraints = false
        inspectorDivider.backgroundColor = .separator
        view.addSubview(inspectorDivider)

        addChild(inspectorHost)
        inspectorHost.view.translatesAutoresizingMaskIntoConstraints = false
        inspectorHost.view.backgroundColor = .secondarySystemBackground
        view.addSubview(inspectorHost.view)
        inspectorHost.didMove(toParent: self)

        pageTrailingToEdge = pageHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        pageTrailingToInspector = pageHost.view.trailingAnchor.constraint(equalTo: inspectorDivider.leadingAnchor)
        let inspectorWidth = inspectorHost.view.widthAnchor.constraint(equalToConstant: 260)
        inspectorWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            pageHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageHost.view.topAnchor.constraint(equalTo: view.topAnchor),
            pageHost.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pageTrailingToEdge,
            inspectorDivider.widthAnchor.constraint(equalToConstant: 1.0 / traitCollection.displayScale),
            inspectorDivider.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            inspectorDivider.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            inspectorHost.view.leadingAnchor.constraint(equalTo: inspectorDivider.trailingAnchor),
            inspectorHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            inspectorHost.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            inspectorHost.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            inspectorWidth,
            inspectorHost.view.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            inspectorHost.view.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
        inspectorDivider.isHidden = true
        inspectorHost.view.isHidden = true
    }

    func apply(config: ShellConfiguration, isCollapsed: Bool, hasSidebar: Bool) {
        loadViewIfNeeded()
        lastConfig = config
        isCollapsedSplit = isCollapsed
        if navigationItem.title != config.title { navigationItem.title = config.title }
        if navigationItem.hidesBackButton != !hasSidebar { navigationItem.hidesBackButton = !hasSidebar }
        pageHost.rootView = config.detail
        syncSide(config: config, isCollapsed: isCollapsed)
        syncBar(config: config, isCollapsed: isCollapsed)
    }

    private func syncSide(config: ShellConfiguration, isCollapsed: Bool) {
        let showInline = config.side != nil && !isCollapsed && sideShownRegular
        if showInline, let side = config.side {
            inspectorHost.rootView = AnyView(SideRailScroll(pane: side, ctx: config.ctx))
        }
        if inspectorHost.view.isHidden == showInline {
            inspectorDivider.isHidden = !showInline
            inspectorHost.view.isHidden = !showInline
            pageTrailingToEdge.isActive = !showInline
            pageTrailingToInspector.isActive = showInline
        }
        let jumped = config.session.pointings != lastPointings || config.navigation != lastSideNavigation
        lastPointings = config.session.pointings
        lastSideNavigation = config.navigation
        if config.side == nil || !isCollapsed || jumped {
            dismissCompactSide()
        } else if sideShownCompact, let side = config.side {
            presentOrUpdateCompactSide(side: side, ctx: config.ctx)
        }
    }

    private func toggleSide() {
        guard let config = lastConfig, config.side != nil else { return }
        if isCollapsedSplit {
            sideShownCompact.toggle()
            if sideShownCompact, let side = config.side {
                presentOrUpdateCompactSide(side: side, ctx: config.ctx)
            } else {
                dismissCompactSide()
            }
        } else {
            sideShownRegular.toggle()
            syncSide(config: config, isCollapsed: false)
        }
    }

    private func presentOrUpdateCompactSide(side: JSON, ctx: PaneContext) {
        observeCompactSideSession(ctx.session)
        let root = AnyView(SideRailScroll(pane: side, ctx: ctx))
        if let nav = compactSideNav, nav.presentingViewController != nil {
            compactSideHost?.rootView = root
            return
        }
        let host = UIHostingController(rootView: root)
        host.navigationItem.title = "On this page"
        host.navigationItem.largeTitleDisplayMode = .never
        host.navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done, target: self, action: #selector(closeCompactSide)
        )
        let nav = UINavigationController(rootViewController: host)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.delegate = self
        }
        compactSideHost = host
        compactSideNav = nav
        if presentedViewController == nil {
            present(nav, animated: true)
        }
    }

    private func observeCompactSideSession(_ session: Session) {
        sideObservationToken += 1
        let token = sideObservationToken
        withObservationTracking {
            _ = session.pointings
            _ = session.navigation
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.sideObservationToken == token, self.sideShownCompact else { return }
                self.dismissCompactSide()
            }
        }
    }

    @objc private func closeCompactSide() { dismissCompactSide() }

    private func dismissCompactSide() {
        sideShownCompact = false
        sideObservationToken += 1
        if let nav = compactSideNav, nav.presentingViewController != nil {
            nav.dismiss(animated: true)
        }
        compactSideNav = nil
        compactSideHost = nil
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        sideShownCompact = false
        sideObservationToken += 1
        compactSideNav = nil
        compactSideHost = nil
    }

    private func syncBar(config: ShellConfiguration, isCollapsed: Bool) {
        var items = config.bar(isCollapsed)
        if config.side != nil {
            items.append(
                .button(
                    id: "__moldable.side",
                    title: "On this page",
                    systemImage: "sidebar.right",
                    placement: isCollapsed ? .bottom : .primary
                ) { [weak self] in self?.toggleSide() }
            )
        }
        let bars = barBuilder.build(items: items)
        if navigationItem.leftBarButtonItems ?? [] != bars.left { navigationItem.leftBarButtonItems = bars.left }
        if navigationItem.rightBarButtonItems ?? [] != bars.right { navigationItem.rightBarButtonItems = bars.right }
        toolbarItems = bars.bottom
        if navigationController?.topViewController === self {
            navigationController?.setToolbarHidden(bars.bottom.isEmpty, animated: false)
        }
    }
}

@MainActor
private final class UIKitBarBuilder {
    struct BuiltBars {
        let left: [UIBarButtonItem]
        let right: [UIBarButtonItem]
        let bottom: [UIBarButtonItem]
    }

    private var cachedBarItems: [String: UIBarButtonItem] = [:]
    private var barActions: [String: @MainActor () -> Void] = [:]
    private(set) var activeShortcuts: [BoundShortcut] = []

    func build(items: [BarItem]) -> BuiltBars {
        barActions.removeAll(keepingCapacity: true)
        activeShortcuts.removeAll(keepingCapacity: true)
        var navBar: [UIBarButtonItem] = []
        var primaryBar: [UIBarButtonItem] = []
        var bottomLead: [UIBarButtonItem] = []
        var bottomTrail: [UIBarButtonItem] = []
        for item in items {
            collectShortcuts(from: item)
            let uiItem = barButton(for: item)
            switch item.placement {
            case .navigation: navBar.append(uiItem)
            case .primary: primaryBar.append(uiItem)
            case .bottom:
                if item.id == "__moldable.side" { bottomTrail.append(uiItem) } else { bottomLead.append(uiItem) }
            }
        }
        var bottom: [UIBarButtonItem] = []
        for (idx, item) in bottomLead.enumerated() {
            if idx > 0 { bottom.append(.fixedSpace(16)) }
            bottom.append(item)
        }
        if !bottomTrail.isEmpty {
            bottom.append(.flexibleSpace())
            bottom.append(contentsOf: bottomTrail)
        }
        // UIKit orders rightBarButtonItems from trailing edge inward: reverse so primary
        // items appear left-to-right in declaration order.
        return BuiltBars(left: navBar, right: Array(primaryBar.reversed()), bottom: bottom)
    }

    private func barButton(for item: BarItem) -> UIBarButtonItem {
        let image = UIImage(systemName: item.systemImage)
        let button = cachedBarItems[item.id] ?? UIBarButtonItem(title: item.title, image: image, target: nil, action: nil)
        cachedBarItems[item.id] = button
        button.title = item.title
        button.image = image
        button.accessibilityLabel = item.title
        button.isEnabled = item.enabled
        switch item.role {
        case .action(let run):
            barActions[item.id] = run
            button.menu = nil
            button.primaryAction = UIAction(title: item.title, image: image) { [weak self] _ in
                self?.barActions[item.id]?()
            }
        case .menu(let entries):
            button.primaryAction = nil
            button.menu = makeMenu(title: "", entries: entries)
        case .status, .ask:
            // (a request to a model is the designer's, whose bar is its own: DesignerScreen)
            button.menu = nil
            button.primaryAction = nil
            button.isEnabled = false
        }
        return button
    }

    private func makeMenu(title: String, image: String? = nil, entries: [BarMenuEntry]) -> UIMenu {
        var groups: [[UIMenuElement]] = [[]]
        for entry in entries {
            switch entry {
            case .divider:
                if !groups[groups.count - 1].isEmpty { groups.append([]) }
            case .button(let label, let symbol, let enabled, _, let action):
                let uiAction = UIAction(
                    title: label,
                    image: symbol.flatMap { UIImage(systemName: $0) },
                    attributes: enabled ? [] : [.disabled]
                ) { _ in action() }
                groups[groups.count - 1].append(uiAction)
            case .submenu(let label, let symbol, let subItems):
                groups[groups.count - 1].append(makeMenu(title: label, image: symbol, entries: subItems))
            }
        }
        let nonEmpty = groups.filter { !$0.isEmpty }
        let children: [UIMenuElement] =
            nonEmpty.count <= 1
            ? (nonEmpty.first ?? [])
            : nonEmpty.map { UIMenu(title: "", options: .displayInline, children: $0) }
        return UIMenu(title: title, image: image.flatMap { UIImage(systemName: $0) }, children: children)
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

extension BarShortcut {
    var uiFlags: UIKeyModifierFlags {
        var flags: UIKeyModifierFlags = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.alternate) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return flags
    }
}
#endif

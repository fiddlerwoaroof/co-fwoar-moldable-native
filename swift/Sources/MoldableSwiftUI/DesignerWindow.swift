#if os(macOS)
import AppKit
import MoldableCore
import SwiftUI

// The designer on the Mac: a window of its own, as a document's is — its outline in the
// sidebar, the working copy drawn beside it, the node's properties in the inspector; its
// bar the window's toolbar, filled from the command table in force; Undo and Redo the Edit
// menu's, Save the File menu's; its close button marked while there is something to save.

/// One designer's window.
@MainActor
final class DesignerWindow: NSWindowController {
    let designer: Designer
    private let manager: FrameManager
    private let split = NSSplitViewController()
    let sidebar = DesignerSidebar()
    private let canvas = SafeColumnController()
    private let inspector = SafeColumnController()
    private let inspectorItem: NSSplitViewItem
    private let bar = MacToolbarBridge()
    private let typing: DesignerUndo
    private var drawn = 0
    private var saves = 0
    /// Told when the copy is saved, when the window is gone, and when the server's own
    /// designer is to be shown in its place.
    var onSave: () -> Void = {}
    var onClose: () -> Void = {}
    var onElsewhere: () -> Void = {}

    init(_ designer: Designer, manager: FrameManager) {
        self.designer = designer
        self.manager = manager
        typing = DesignerUndo(designer)
        inspectorItem = NSSplitViewItem(inspectorWithViewController: inspector)
        let outline = NSSplitViewItem(sidebarWithViewController: sidebar)
        outline.minimumThickness = 200
        outline.maximumThickness = 400
        let middle = NSSplitViewItem(viewController: canvas)
        middle.minimumThickness = 320
        inspectorItem.minimumThickness = 260
        inspectorItem.maximumThickness = 420
        // (folded away by the designer's own command, so the bar says which it is)
        inspectorItem.canCollapse = false
        for item in [outline, middle, inspectorItem] { split.addSplitViewItem(item) }

        let window = NSWindow(contentViewController: split)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.contentMinSize = NSSize(width: 800, height: 420)
        super.init(window: window)
        window.delegate = self
        bar.splitView = split.splitView
        window.toolbar = bar.toolbar
        sidebar.run = { [weak designer] command in Task { await designer?.run(command) } }
        sidebar.drag = { [weak designer] held in Task { await designer?.drag(held) } }
        sidebar.dragEnded = { [weak designer] in Task { await designer?.dragEnded() } }
        sidebar.drop = { [weak designer] command in Task { await designer?.drop(command) } }
        canvas.setRootView(AnyView(DesignerCanvas(designer: designer, manager: manager)))
        inspector.setRootView(AnyView(DesignerInspector(designer: designer, manager: manager)))
        follow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Draw the window's own parts by what the designer shows, again whenever that changes.
    private func follow() {
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    private func refresh() {
        guard let window else { return }
        window.title = designer.title.isEmpty ? "Designer" : designer.title
        window.subtitle = designer.subtitle
        window.isDocumentEdited = designer.isEdited
        sidebar.apply(outline: designer.shown["outline"]?["gadget"] ?? [:], palette: designer.shown["palette"] ?? [:])
        bar.update(items: barItems(), hasSidebar: true)
        if inspectorItem.isCollapsed == designer.showsProperties {
            (window.isVisible ? inspectorItem.animator() : inspectorItem).isCollapsed = !designer.showsProperties
        }
        if drawn != designer.drawings {
            // (what was typed is in the copy: its history is the designer's from here)
            drawn = designer.drawings
            typing.removeAllActions()
        }
        if saves != designer.saves {
            saves = designer.saves
            onSave()
        }
        if designer.isElsewhere {
            onElsewhere()
            close()
        }
    }

    /// The commands of the table in force that take a place in a bar, each presented in
    /// the view it names for the toolbar (co.fwoar.moldable.command-views): a toggle — one
    /// of the two states of a switch, Hide Properties and Show Properties — only where it
    /// applies, its twin standing in its place; the request to a model (design-ask's
    /// "design-ask") as the box, the model picker and Ask, in the window's toolbar as it
    /// is in the browser's (facts#f8d3f2e8); every other a button, disabled where it does
    /// not apply, saying why (facts#80164612).
    private func barItems() -> [BarItem] {
        designer.session.toolbarCommands.compactMap { command in
            let enabled = designer.enabled(command.name)
            if command.isToggle, !enabled { return nil }
            if command.toolbarView == "design-ask" { return askItem(command) }
            return .button(
                id: command.name, title: command.title, systemImage: command.symbol ?? "circle",
                help: enabled ? nil : whyNot(command.name), enabled: enabled
            ) { [weak designer] in Task { await designer?.run([.string(command.name)]) } }
        }
    }

    /// What would make a command apply: the operation the session lacks, else its hint.
    private func whyNot(_ name: String) -> String? {
        designer.session.withheld(name) ?? designer.session.commandTable?["commands"]?[name]?["hint"]?.string
    }

    /// The request to a model, as the designer says it may be made (its "ask"): sent, it
    /// runs the command with what was typed and the model chosen.
    private func askItem(_ command: TableCommand) -> BarItem {
        let ask = designer.shown["ask"] ?? [:]
        let models = (ask["models"]?.array ?? []).compactMap { m -> BarAsk.Model? in
            guard let id = m["id"]?.string else { return nil }
            return BarAsk.Model(id: id, label: m["label"]?.string ?? id)
        }
        let can = ask["can"]?.bool == true && !models.isEmpty
        let spec = BarAsk(
            placeholder: "Ask for a change (about the selected component)",
            models: models,
            chosen: ask["default"]?.string,
            sending: ask["asking"]?.bool == true,
            refusal: can ? nil : "This session may not ask a model (the 'ask' operation), or the server offers none."
        ) { [weak designer] request, model in
            Task { await designer?.run([.string(command.name), .string(request), .string(model)]) }
        }
        return BarItem(
            id: command.name, title: command.title, systemImage: command.symbol ?? "sparkles",
            help: spec.refusal, enabled: can, role: .ask(spec)
        )
    }
}

// MARK: - Closing it

extension DesignerWindow: NSWindowDelegate {
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { typing }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard designer.isEdited else { return true }
        Task { if await mayGo() { close() } }
        return false
    }

    func windowWillClose(_ notification: Notification) { onClose() }

    /// Ask what is to become of changes not saved, as a document's window does -> whether
    /// the window may go.
    func mayGo() async -> Bool {
        guard designer.isEdited, let window else { return true }
        // (asked already: the sheet is up)
        guard window.attachedSheet == nil else { return false }
        window.makeKeyAndOrderFront(nil)
        let canSave = designer.enabled("designer-save")
        let answer = await Self.question(designer.title, canSave: canSave).beginSheetModal(for: window)
        if canSave, answer == .alertFirstButtonReturn { return await designer.save() }
        return answer == (canSave ? .alertThirdButtonReturn : .alertSecondButtonReturn)
    }

    /// The question a document's window asks; where the session may not save, only whether to
    /// lose the changes.
    static func question(_ title: String, canSave: Bool) -> NSAlert {
        let alert = NSAlert()
        if canSave {
            alert.messageText = "Do you want to save the changes made to “\(title)”?"
            alert.informativeText = "Your changes will be lost if you don’t save them."
            alert.addButton(withTitle: "Save")
        } else {
            alert.messageText = "Do you want to discard the changes made to “\(title)”?"
            alert.informativeText = "You aren’t allowed to save on this server, so your changes will be lost."
        }
        alert.addButton(withTitle: "Cancel")
        let discard = alert.addButton(withTitle: canSave ? "Don’t Save" : "Discard Changes")
        discard.hasDestructiveAction = true
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        return alert
    }
}

/// The window's undo manager, which the Edit menu's Undo and Redo ask: first of what is being
/// typed in a field, then of the working copy, by the designer's own commands.
private final class DesignerUndo: UndoManager {
    private weak var designer: Designer?

    init(_ designer: Designer) {
        self.designer = designer
        super.init()
    }

    override var canUndo: Bool { super.canUndo || applies("designer-undo") }
    override var canRedo: Bool { super.canRedo || applies("designer-redo") }
    override func undo() { if super.canUndo { super.undo() } else { run("designer-undo") } }
    override func redo() { if super.canRedo { super.redo() } else { run("designer-redo") } }

    private func applies(_ name: String) -> Bool {
        MainActor.assumeIsolated { designer?.isOpen == true && designer?.enabled(name) == true }
    }

    private func run(_ name: String) {
        MainActor.assumeIsolated {
            guard let designer else { return }
            Task { await designer.run([.string(name)]) }
        }
    }
}

// MARK: - The sidebar

/// The outline, and under it the buttons that place a component and take one away: + shows
/// the library of components, as Xcode's is shown — a popover to drag one from into the
/// outline, or to double-click one in to place it where a click would.
@MainActor
final class DesignerSidebar: NSViewController {
    let outline = OutlineGadgetController()
    let library = OutlineGadgetController()
    let libraryPopover = NSPopover()
    var run: (JSON) -> Void = { _ in }
    /// Something taken hold of, with what it holds; let go of anywhere; let go of in the
    /// outline at a place it takes it, with the command that does it.
    var drag: (JSON) -> Void = { _ in }
    var dragEnded: () -> Void = {}
    var drop: (JSON) -> Void = { _ in }
    private let add = NSButton()
    private let remove = NSButton()
    private var spec: JSON = .null
    private var palette: JSON = [:]

    override func loadView() {
        addChild(outline)
        for (button, symbol, label, action) in [
            (add, "plus", "Show the components", #selector(showLibrary(_:))),
            (remove, "minus", "Remove the component", #selector(removeChosen)),
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.isBordered = false
            button.toolTip = label
            button.target = self
            button.action = action
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        let buttons = NSStackView(views: [add, remove])
        buttons.spacing = 4
        let all = NSView()
        for part in [outline.view, buttons] {
            part.translatesAutoresizingMaskIntoConstraints = false
            all.addSubview(part)
        }
        NSLayoutConstraint.activate([
            outline.view.topAnchor.constraint(equalTo: all.topAnchor),
            outline.view.leadingAnchor.constraint(equalTo: all.leadingAnchor),
            outline.view.trailingAnchor.constraint(equalTo: all.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: outline.view.bottomAnchor, constant: 4),
            buttons.leadingAnchor.constraint(equalTo: all.leadingAnchor, constant: 10),
            buttons.bottomAnchor.constraint(equalTo: all.bottomAnchor, constant: -6),
        ])
        outline.choose = { [weak self] id in
            guard let self, let command = self.spec["value-changed"]?.array else { return }
            self.run(.array(command + [.string(id)]))
        }
        outline.began = { [weak self] in self?.drag($0) }
        outline.ended = { [weak self] in self?.dragEnded() }
        outline.dropped = { [weak self] in self?.drop($0) }
        outline.label = "Outline"

        library.label = "Components"
        library.loadViewIfNeeded()
        library.preferredContentSize = NSSize(width: 300, height: 400)
        library.activated = { [weak self] command in
            self?.libraryPopover.performClose(nil)
            self?.run(command)
        }
        library.began = { [weak self] in self?.drag($0) }
        library.ended = { [weak self] in
            self?.libraryPopover.performClose(nil)
            self?.dragEnded()
        }
        libraryPopover.contentViewController = library
        libraryPopover.behavior = .transient
        view = all
    }

    func apply(outline spec: JSON, palette: JSON) {
        loadViewIfNeeded()
        self.spec = spec
        self.palette = palette
        outline.apply(spec)
        library.apply(palette["library"] ?? [:])
        add.isEnabled = !(palette["library"]?["rows"]?.array ?? []).isEmpty
        remove.isEnabled = palette["remove"]?["enabled"]?.bool == true
    }

    @objc private func showLibrary(_ sender: NSButton) {
        guard !libraryPopover.isShown else { return libraryPopover.performClose(nil) }
        libraryPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    @objc private func removeChosen() {
        if let command = palette["remove"]?["activate"] { run(command) }
    }
}

// MARK: - The designers open

/// The designers open, each in its window.
@MainActor
@Observable
final class Designers {
    static let shared = Designers()
    private(set) var windows: [DesignerWindow] = []
    /// The one whose window is in front: what the File menu's Save saves.
    private(set) var front: Designer?
    @ObservationIgnored private var watching: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            watching.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.look() }
                })
        }
    }

    private func look() {
        let now = windows.first { $0.window?.isKeyWindow == true }?.designer
        if front !== now { front = now }
    }

    /// Open a designer on what `opener` was asked to mold — or bring the one open on it to
    /// the front. `elsewhere` shows the server's own, where that is what the server has.
    func open(_ molded: MoldedView, beside opener: Session, manager: FrameManager, elsewhere: @escaping () -> Void) {
        if let open = windows.first(where: { $0.designer.address == molded.address && $0.designer.session.isBeside(opener) }) {
            open.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = DesignerWindow(Designer(molded.address, beside: opener), manager: manager)
        controller.onSave = { [weak opener] in Task { await opener?.moldedBeside() } }
        controller.onElsewhere = elsewhere
        controller.onClose = { [weak self, weak controller] in
            self?.windows.removeAll { $0 === controller }
            self?.look()
        }
        windows.append(controller)
        controller.window?.center()
        controller.showWindow(nil)
        Task { await controller.designer.open() }
    }

    /// Every designer with changes not saved asked about, one after another -> whether the
    /// application may quit.
    func mayQuit() async -> Bool {
        for window in windows where !(await window.mayGo()) { return false }
        return true
    }
}

/// An application's delegate that does not quit over a designer's unsaved changes: an app
/// with designers adopts it (`@NSApplicationDelegateAdaptor`), or asks it.
@MainActor
public final class MoldableAppDelegate: NSObject, NSApplicationDelegate {
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Designers.shared.windows.contains(where: \.designer.isEdited) else { return .terminateNow }
        Task { sender.reply(toApplicationShouldTerminate: await Designers.shared.mayQuit()) }
        return .terminateLater
    }
}

/// File > Save, for the designer in front.
struct DesignerCommands: Commands {
    var body: some Commands {
        CommandGroup(before: .saveItem) {
            let front = Designers.shared.front
            Button("Save") { Task { _ = await front?.save() } }
                .keyboardShortcut("s")
                .disabled(front?.enabled("designer-save") != true)
        }
    }
}
#endif

import MoldableCore
import SwiftUI

// The command table as the menu bar and toolbar. A command that declares `:menu`
// or `:toolbar` (`:label`, else its doc; `:symbol` SF Symbol; `:keys` e.g.
// "cmd+opt+i"; `:sheet` true when it opens a sheet; `:order` sort key) becomes an
// item in `MoldableCommands` or a toolbar (`Session.toolbarCommands`): chosen, it runs
// through the session like any other command, and asks for what it lacks. One that
// is not enabled now (`Session.enabled`: the command says when it applies) is drawn
// disabled in the menu bar; an application's toolbar does the same with its items.
//
// A command is a presentation type: what stands for it is drawn in the view it names
// for the place (`:views`, co.fwoar.moldable.command-views) — in a menu "item" (its title
// and symbol) or "plain" (its title alone); in a toolbar "button", "icon", "segment",
// "toggle" (drawn only where it applies: its twin stands in its place), or a view of
// its own that a port draws natively where it has one (the designer's "design-ask")
// and as a button where it has none.

extension FocusedValues {
    /// The session of the window in front: what the menu bar's commands run in.
    @Entry public var moldableSession: Session?
}

/// A command of `session.commandTable` with UI chrome metadata (`:menu`, `:toolbar`,
/// `:label`, `:symbol`, `:keys`, `:sheet`, `:order`).
public struct TableCommand: Identifiable, Equatable, Sendable {
    public let name: String
    public let title: String
    public let shortTitle: String
    public let customID: String?
    public let menu: String?
    public let toolbar: String?
    public let symbol: String?
    public let keys: String?
    public let order: Double
    /// The view it is presented in in a toolbar ("button" where it names none).
    public let toolbarView: String
    /// The view it is presented in in a menu ("item" where it names none).
    public let menuView: String
    /// Whether it asks for arguments or opens a sheet (its menu item title then ends in `…`).
    public let asks: Bool
    public var id: String { name }

    public init(
        name: String,
        title: String,
        shortTitle: String? = nil,
        customID: String? = nil,
        menu: String? = nil,
        toolbar: String? = nil,
        symbol: String? = nil,
        keys: String? = nil,
        order: Double = 50,
        asks: Bool = false,
        toolbarView: String = "button",
        menuView: String = "item"
    ) {
        self.name = name
        self.title = title
        self.shortTitle = shortTitle ?? title
        self.customID = customID
        self.menu = menu
        self.toolbar = toolbar
        self.symbol = symbol
        self.keys = keys
        self.order = order
        self.asks = asks
        self.toolbarView = toolbarView
        self.menuView = menuView
    }

    init?(name: String, json c: JSON) {
        let menu = c["menu"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let toolbar = c["toolbar"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        guard menu != nil || toolbar != nil else { return nil }
        let title = c["label"]?.string ?? c["doc"]?.string ?? name
        self.init(
            name: name,
            title: title,
            shortTitle: c["short-label"]?.string.flatMap { $0.isEmpty ? nil : $0 },
            customID: c["id"]?.string.flatMap { $0.isEmpty ? nil : $0 },
            menu: menu,
            toolbar: toolbar,
            symbol: c["symbol"]?.string.flatMap { $0.isEmpty ? nil : $0 },
            // a chord (:keys, "cmd+shift+h"), else the one character of :key with no modifier
            // (of several chords the first: another is for a browser that keeps the first)
            keys: c["keys"]?.string ?? c["keys"]?.array?.first?.string ?? c["key"]?.string,
            order: c["order"]?.number ?? 50,
            asks: !(c["args"]?.array ?? []).isEmpty || c["sheet"]?.bool == true,
            toolbarView: c["views"]?["toolbar"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "button",
            menuView: c["views"]?["menu"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "item"
        )
    }

    /// Whether it is one state of a switch that is two commands (its toolbar view
    /// "toggle"): drawn only where it applies, its twin standing in its place.
    public var isToggle: Bool { toolbarView == "toggle" }

    /// Whether it is drawn in a toolbar as a menu of the values its one argument may take
    /// (its toolbar view "choices"): what the core says it offers (`Session.choices`).
    public var isChoices: Bool { toolbarView == "choices" }

    /// Title formatted with a trailing ellipsis when `asks` is true.
    public var menuTitle: String {
        asks && !title.hasSuffix("…") ? title + "…" : title
    }

    private static func ordered(_ a: TableCommand, _ b: TableCommand) -> Bool {
        a.order != b.order ? a.order < b.order : a.title < b.title
    }

    /// The table's commands that name a menu, by menu (in order of name) and, in each, by
    /// `:order` then title.
    public static func menus(in table: JSON?) -> [(menu: String, items: [TableCommand])] {
        guard case .object(let commands)? = table?["commands"] else { return [] }
        let items = commands.compactMap { name, c -> TableCommand? in
            guard let cmd = TableCommand(name: name, json: c), cmd.menu != nil else { return nil }
            return cmd
        }
        return Dictionary(grouping: items, by: { $0.menu ?? "" })
            .map { (menu: $0.key, items: $0.value.sorted(by: ordered)) }
            .sorted { $0.menu < $1.menu }
    }

    /// A toolbar's rows ([[command, group, label, title, symbol, gated, key, other-key] ...], as the core
    /// has them: `Session.toolbarRows`) as commands, in the rows' order: each with what
    /// its command says of itself in `table` (its label and short label, its key, its
    /// menu, whether it asks), its group the row's. A row whose command the table does
    /// not hold (rows an application says itself) is what the row says: its label, its symbol.
    public static func toolbar(_ rows: [[JSON]], in table: JSON?) -> [TableCommand] {
        rows.compactMap { row -> TableCommand? in
            guard let name = row.first?.string, row.count > 1, let group = row[1].string, !group.isEmpty else { return nil }
            if let said = table?["commands"]?[name], let cmd = TableCommand(name: name, json: said), cmd.toolbar == group {
                return cmd
            }
            let label = row.count > 2 ? row[2].string : nil
            let symbol = row.count > 4 ? row[4].string.flatMap { $0.isEmpty ? nil : $0 } : nil
            let view = row.count > 8 ? row[8].string.flatMap { $0.isEmpty ? nil : $0 } : nil
            return TableCommand(name: name, title: label ?? name, toolbar: group, symbol: symbol, toolbarView: view ?? "button")
        }
    }

    /// Its key parsed into `BarShortcut` (`"cmd+shift+l"` -> `⇧⌘L`), or nil where none is
    /// named or it cannot be read.
    public var barShortcut: BarShortcut? {
        guard let keys else { return nil }
        let parts = keys.lowercased().split(separator: "+").map(String.init)
        guard let last = parts.last, last.count == 1, let char = last.first else { return nil }
        var modifiers: BarShortcut.Modifiers = []
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command": modifiers.insert(.command)
            case "shift": modifiers.insert(.shift)
            case "opt", "option", "alt": modifiers.insert(.option)
            case "ctrl", "control": modifiers.insert(.control)
            default: return nil
            }
        }
        return BarShortcut(char, modifiers: modifiers)
    }

    /// Its key where it is a toolbar item: none for a command that is in a menu too, whose
    /// key the menu bar binds (`MoldableCommands`) — a chord bound by both would be listed
    /// twice on an iPad, and on a Mac taken by the toolbar before the menu.
    public var toolbarShortcut: BarShortcut? {
        menu == nil ? barShortcut : nil
    }

    /// Its key as SwiftUI's `KeyboardShortcut`: derived from `barShortcut`.
    public var shortcut: KeyboardShortcut? {
        guard let bar = barShortcut else { return nil }
        var modifiers: EventModifiers = []
        if bar.modifiers.contains(.command) { modifiers.insert(.command) }
        if bar.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if bar.modifiers.contains(.option) { modifiers.insert(.option) }
        if bar.modifiers.contains(.control) { modifiers.insert(.control) }
        return KeyboardShortcut(KeyEquivalent(bar.key), modifiers: modifiers)
    }
}

public typealias MenuCommand = TableCommand

// The toolbar is the core's to say: which commands take a place in one, in which group
// and in what order (`co.fwoar.moldable-native.loop/toolbar`, the rows the frame's
// `:commands` provides live — the browser's bar holds the same). Nothing here sorts or
// groups: a port's bar is these, in this order, less the groups it has another control for.
extension Session {
    /// The commands that take a place in a toolbar now, in a bar's order: by group — the
    /// frame's own last, so what a shown document adds comes before what is always there
    /// — and in each by their order. Of the table in force (the shown document's over
    /// the frame's), so a document's command that names a group is among them while it
    /// is shown.
    public var toolbarCommands: [TableCommand] { TableCommand.toolbar(toolbarRows, in: commandTable) }

    /// The toolbar's commands of one group (`:toolbar`), in their order.
    public func toolbarGroup(_ group: String) -> [TableCommand] { toolbarCommands.filter { $0.toolbar == group } }

    /// The toolbar's groups, in a bar's order.
    public var toolbarGroups: [String] {
        toolbarCommands.reduce(into: []) { groups, cmd in
            if let group = cmd.toolbar, groups.last != group { groups.append(group) }
        }
    }

    /// The commands a bar holds that leaves out the groups `without` (those the
    /// application places elsewhere), in a bar's order (as
    /// the browser's bar keeps them: `co.fwoar.moldable.toolbar/kept`).
    /// A toggle that does not apply is not among them: its twin stands in its place (as the
    /// browser's command loop hides it: `co.fwoar.moldable.interact/hidden`); every other
    /// is, drawn disabled where it does not apply.
    public func barCommands(without: [String] = []) -> [TableCommand] {
        toolbarCommands.filter { cmd in
            !without.contains { $0 == cmd.toolbar } && !(cmd.isToggle && !enabled(cmd.name))
        }
    }

    /// A command of the toolbar as a bar's item (`id` its identifier there), in the view it
    /// names for the toolbar: "choices", a pull-down menu of the values its argument may
    /// take, the one it stands at checked and named as the menu's title (`choices(_:)`),
    /// each chosen running it with that value; any other, a button that runs it. Disabled
    /// where it does not apply, saying what would enable it (`withheld`: facts#80164612).
    public func barItem(_ cmd: TableCommand, id: String, placement: BarItem.Placement = .primary) -> BarItem {
        let name = cmd.name
        let on = enabled(name)
        let help = on ? cmd.title : (withheld(name) ?? cmd.title)
        if cmd.isChoices, let offered = choices(name) {
            let entries: [BarMenuEntry] = offered.options.map { option in
                .button(title: option.text, systemImage: option.value == offered.value ? "checkmark" : nil) { [weak self] in
                    self?.choose(name, option.value)
                }
            }
            let held = offered.options.first { $0.value == offered.value }?.text
            return .menu(
                id: id, title: held ?? cmd.shortTitle, systemImage: cmd.symbol ?? "list.bullet", help: help,
                placement: placement, enabled: on, items: entries)
        }
        return .button(
            id: id, title: cmd.title, systemImage: cmd.symbol ?? "circle", help: help, placement: placement,
            enabled: on, key: cmd.toolbarShortcut
        ) { [weak self] in Task { await self?.run([.string(name)]) } }
    }
}

/// The menu bar's menus made from the focused window's command table. Put it in an
/// app's scene: `.commands { MoldableCommands() }`. There is room for four menus of
/// the table's own (SwiftUI's menu bar is declared, not built).
public struct MoldableCommands: Commands {
    @FocusedValue(\.moldableSession) private var session

    public init() {}

    public var body: some Commands {
        #if os(macOS)
        DesignerCommands()
        #endif
        let menus = TableCommand.menus(in: session?.commandTable)
        // a slot with no menu of the table's is no menu at all
        if menus.count > 0 { CommandMenu(menus[0].menu) { items(menus, 0) } }
        if menus.count > 1 { CommandMenu(menus[1].menu) { items(menus, 1) } }
        if menus.count > 2 { CommandMenu(menus[2].menu) { items(menus, 2) } }
        if menus.count > 3 { CommandMenu(menus[3].menu) { items(menus, 3) } }
    }

    @ViewBuilder
    private func items(_ menus: [(menu: String, items: [TableCommand])], _ i: Int) -> some View {
        if menus.indices.contains(i), let session {
            ForEach(menus[i].items) { c in
                let run = { _ = Task { await session.run([.string(c.name)]) } }
                Group {
                    // (presented in the view it names for a menu: "plain", its title alone)
                    if let symbol = c.symbol, c.menuView != "plain" {
                        Button(c.menuTitle, systemImage: symbol, action: run)
                    } else {
                        Button(c.menuTitle, action: run)
                    }
                }
                .keyboardShortcut(c.shortcut)
                .disabled(!session.enabled(c.name))
                // (a menu keeps what may not be done, disabled: pointed at, it says why)
                .help(session.withheld(c.name) ?? "")
            }
        }
    }
}

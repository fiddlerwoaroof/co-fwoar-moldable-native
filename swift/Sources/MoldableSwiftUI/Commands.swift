import MoldableCore
import SwiftUI

// The command table as the menu bar and toolbar. A command that declares `:menu`
// or `:toolbar` (`:label`, else its doc; `:symbol` SF Symbol; `:keys` e.g.
// "cmd+opt+i"; `:sheet` true when it opens a sheet; `:order` sort key) becomes an
// item in `MoldableCommands` or `TableCommand.toolbarGroup(_:in:)`: chosen, it runs
// through the session like any other command, and asks for what it lacks. One that
// is not enabled now (`Session.enabled`: the command says when it applies) is drawn
// disabled in the menu bar; an application's toolbar does the same with its items.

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
        asks: Bool = false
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
            asks: !(c["args"]?.array ?? []).isEmpty || c["sheet"]?.bool == true
        )
    }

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

    /// The table's commands belonging to `group` (`:toolbar`), sorted by `:order` then title.
    public static func toolbarGroup(_ group: String, in table: JSON?) -> [TableCommand] {
        guard case .object(let commands)? = table?["commands"] else { return [] }
        return commands.compactMap { name, c -> TableCommand? in
            guard let cmd = TableCommand(name: name, json: c), cmd.toolbar == group else { return nil }
            return cmd
        }
        .sorted(by: ordered)
    }

    /// The group a frame's own toolbar commands are in (the palette's): the last in a bar,
    /// as the framework's own toolbar has it (`co.fwoar.moldable.toolbar/frame-group`).
    public static let frameToolbarGroup = "primary"

    /// The toolbar groups the table's commands name, by name — the frame's own
    /// (`frameToolbarGroup`) last, so what a shown document adds comes before what is
    /// always there. The table is the one in force (the shown document's over the
    /// frame's), so a document's command that names a group is among them while it is shown.
    public static func toolbarGroups(in table: JSON?) -> [String] {
        guard case .object(let commands)? = table?["commands"] else { return [] }
        let named = Set(commands.compactMap { name, c in TableCommand(name: name, json: c)?.toolbar })
        return named.sorted {
            ($0 == frameToolbarGroup ? 1 : 0, $0) < ($1 == frameToolbarGroup ? 1 : 0, $1)
        }
    }

    /// The commands a bar holds that leaves out the groups `without` (those the application
    /// places elsewhere): every other group's, in the groups' order and each group's own —
    /// so a shown document's command that names a group is a bar item while it is shown.
    public static func barGroups(in table: JSON?, without: [String] = []) -> [TableCommand] {
        toolbarGroups(in: table).filter { !without.contains($0) }.flatMap { toolbarGroup($0, in: table) }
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

/// The menu bar's menus made from the focused window's command table. Put it in an
/// app's scene: `.commands { MoldableCommands() }`. There is room for four menus of
/// the table's own (SwiftUI's menu bar is declared, not built).
public struct MoldableCommands: Commands {
    @FocusedValue(\.moldableSession) private var session

    public init() {}

    public var body: some Commands {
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
                if let symbol = c.symbol {
                    Button(c.menuTitle, systemImage: symbol) {
                        Task { await session.run([.string(c.name)]) }
                    }
                    .keyboardShortcut(c.shortcut)
                    .disabled(!session.enabled(c.name))
                } else {
                    Button(c.menuTitle) {
                        Task { await session.run([.string(c.name)]) }
                    }
                    .keyboardShortcut(c.shortcut)
                    .disabled(!session.enabled(c.name))
                }
            }
        }
    }
}

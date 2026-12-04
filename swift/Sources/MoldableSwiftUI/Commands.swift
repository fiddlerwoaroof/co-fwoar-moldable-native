import MoldableCore
import SwiftUI

// The command table as the menu bar. A command that says which menu it belongs in
// (`:menu`; what the item says, `:label`, else its doc; a key that runs it, `:keys`:
// "cmd+opt+i") is an item there, as a
// CLIM command table's menu is: chosen, it runs through the session like any other
// command, and asks for what it lacks — an object pointed at, a value in a sheet. What
// the menus hold is the focused window's table, so it changes with what is shown.

extension FocusedValues {
    /// The session of the window in front: what the menu bar's commands run in.
    @Entry public var moldableSession: Session?
}

/// A command of the table that is in a menu.
struct MenuCommand: Identifiable {
    let name: String
    let title: String
    let menu: String
    let keys: String?
    /// Whether it asks for something before it runs (its title then ends in an ellipsis).
    let asks: Bool
    var id: String { name }

    /// The table's commands that name a menu, by menu (in order of name) and, in each, by
    /// title.
    static func menus(in table: JSON?) -> [(menu: String, items: [MenuCommand])] {
        guard case .object(let commands)? = table?["commands"] else { return [] }
        let items = commands.compactMap { name, c -> MenuCommand? in
            guard let menu = c["menu"]?.string, !menu.isEmpty else { return nil }
            return MenuCommand(
                name: name, title: c["label"]?.string ?? c["doc"]?.string ?? name, menu: menu, keys: c["keys"]?.string,
                asks: !(c["args"]?.array ?? []).isEmpty)
        }
        return Dictionary(grouping: items, by: \.menu)
            .map { (menu: $0.key, items: $0.value.sorted { $0.title < $1.title }) }
            .sorted { $0.menu < $1.menu }
    }

    /// Its key as the platform says one: "cmd+shift+h" -> ⇧⌘H. Nil where it names none,
    /// or names it in a way this does not read.
    var shortcut: KeyboardShortcut? {
        guard let keys else { return nil }
        let parts = keys.lowercased().split(separator: "+").map(String.init)
        guard let last = parts.last, last.count == 1, let char = last.first else { return nil }
        var modifiers: EventModifiers = []
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command": modifiers.insert(.command)
            case "shift": modifiers.insert(.shift)
            case "opt", "option", "alt": modifiers.insert(.option)
            case "ctrl", "control": modifiers.insert(.control)
            default: return nil
            }
        }
        return KeyboardShortcut(KeyEquivalent(char), modifiers: modifiers)
    }
}

/// The menu bar's menus made from the focused window's command table. Put it in an
/// app's scene: `.commands { MoldableCommands() }`. There is room for four menus of
/// the table's own (SwiftUI's menu bar is declared, not built).
public struct MoldableCommands: Commands {
    @FocusedValue(\.moldableSession) private var session

    public init() {}

    public var body: some Commands {
        let menus = MenuCommand.menus(in: session?.commandTable)
        // a slot with no menu of the table's is no menu at all
        if menus.count > 0 { CommandMenu(menus[0].menu) { items(menus, 0) } }
        if menus.count > 1 { CommandMenu(menus[1].menu) { items(menus, 1) } }
        if menus.count > 2 { CommandMenu(menus[2].menu) { items(menus, 2) } }
        if menus.count > 3 { CommandMenu(menus[3].menu) { items(menus, 3) } }
    }

    @ViewBuilder
    private func items(_ menus: [(menu: String, items: [MenuCommand])], _ i: Int) -> some View {
        if menus.indices.contains(i), let session {
            ForEach(menus[i].items) { c in
                Button(c.asks ? c.title + "…" : c.title) {
                    Task { await session.run([.string(c.name)]) }
                }
                .keyboardShortcut(c.shortcut)
            }
        }
    }
}

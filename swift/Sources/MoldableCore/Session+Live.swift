import Foundation
import Observation

// MARK: - Live data: what a component provides as things change, and what follows it
//
// A component may provide a relation whose rows are made where the UI is shown, not
// where it is drawn (`:provides … :live true`): what is being shown (the `:router`'s
// `:current`), the heading being read (a `:scroll-observer`'s `:reading`), the commands
// that take a place in a toolbar (a `:commands`' `:toolbar`). Its pane says the name the
// rows go by ("live"), and a pane that follows it says that name ("follows"). In a
// browser a script publishes the rows and marks or draws again what follows them
// (`co.fwoar.moldable.live`); here the session is asked for them, `rows(of:)`, and a
// view that reads them is drawn again when what they are made of changes (the session
// is observed).
//
// There are two kinds of follower, as in the browser. One has rows of its own, each
// with a key, and marks those the source names (`follows(_:_:)`, `followed(_:)`): a row
// of links, a catalog, a heading index. The other is drawn from the rows themselves (its
// pane says "rows", the kind): it reads `rows(of:)` — the toolbar is the one there is,
// and a port makes its platform's toolbar of those rows (`toolbarRows`), drawing nothing
// in the pane's place.
//
// What a gadget holds — what was typed in a field of a sheet, chosen in its menu — is
// live data too: the gadget says the name it provides its value under ("live", as the
// browser's field provides `:value`), and what it holds is that source's one row
// (`setLive`, `held`). So a sheet's values are read as any live source's are, and are
// not a map of their own.

/// How a port answers for a component that provides live data: the session and the
/// component's pane -> the rows now, or nil where it has none to say.
public typealias LiveProvider = @MainActor @Sendable (Session, JSON) -> [[JSON]]?

/// What is said of one live source: its rows, or none said (nil), and whether a gadget
/// holds them — what was typed or chosen in it, let go of when its sheet is (`release`)
/// — or the application said them, its own to take back. Observed on its own: a view
/// that reads one source is drawn again when that source's rows change, and no other's.
@MainActor
@Observable
final class Said {
    var rows: [[JSON]]?
    @ObservationIgnored var held = false
}

public extension Session {
    /// What is said of `source` (made, with nothing said, where it was never asked
    /// about: what reads it now is drawn again when something is said).
    private func said(of source: String) -> Said {
        if let said = said[source] { return said }
        let made = Said()
        said[source] = made
        return made
    }

    /// Say a live source's rows (the application's own: what nothing here can work out),
    /// or take them back (nil): whatever follows the source is drawn again.
    func publish(_ source: String, _ rows: [[JSON]]?) {
        let said = said(of: source)
        said.held = false
        if said.rows != rows { said.rows = rows }
    }

    /// The rows said of a live source (`publish`, `setLive`), nil where none are: what
    /// `rows(of:)` answers before it asks the port.
    func published(_ source: String) -> [[JSON]]? { said(of: source).rows }

    /// What a gadget holds now (typed, chosen), under the name it provides it by: that
    /// live source's one row. It is the gadget's until it is let go of — its sheet
    /// accepted or cancelled, or (a form's) what it is in drawn again.
    func setLive(_ name: String, _ value: String) {
        let said = said(of: name)
        said.held = true
        let rows: [[JSON]] = [[.string(value)]]
        if said.rows != rows { said.rows = rows }
    }

    /// What a grid holds as its boxes have it, kept under the name it provides it by as it
    /// is written, which is the core's to say (`Core.gridValue`): done before anything
    /// issued after it reads it (`inTurn`).
    func setLive(_ name: String, columns: JSON, rows: [[String]]) {
        writing += 1
        Task {
            await inTurn {
                defer { writing -= 1 }
                if let written = try? await room.ask({ try $0.gridValue(columns: columns, rows: rows) }) { setLive(name, written) }
            }
        }
    }

    /// What is read of what gadgets hold is read once the grids changed before are written:
    /// now, where none is on its way.
    func whenWritten(_ read: @escaping @MainActor () -> Void) {
        guard writing > 0 else { return read() }
        Task {
            await written()
            read()
        }
    }

    internal func written() async {
        while writing > 0 {
            await inTurn {}
            await Task.yield()  // (one whose turn has not been asked for yet)
        }
    }

    /// The one value said of a live source — what a gadget holds under the name — as
    /// text, or nil where nothing is said of it.
    func held(_ name: String) -> String? { published(name)?.first?.first?.string }

    /// What gadgets hold now, by name: what was typed when a command began, kept to
    /// see what changed since (`Clearing`). One is read with `held`; a port reads no
    /// other way.
    internal var heldByGadgets: [String: String] {
        said.reduce(into: [:]) { all, entry in
            if entry.value.held, let value = entry.value.rows?.first?.first?.string { all[entry.key] = value }
        }
    }

    /// Let go of what gadgets hold — all of it (a sheet is over), or those whose name
    /// `named` picks (a form's, when what it is in is drawn again). What the application
    /// said itself is not a gadget's, and stays.
    internal func release(_ named: (String) -> Bool = { _ in true }) {
        for (name, said) in said where said.held && named(name) {
            said.held = false
            if said.rows != nil { said.rows = nil }
        }
    }

    /// Say how a component of the application's own provides its live data: `tag` is the
    /// component's, and `rows` is asked whenever something follows a pane of that tag
    /// that says a live name. (The framework's own — the router, the scroll observer,
    /// the commands — are answered here.)
    func provide(live tag: String, _ rows: @escaping LiveProvider) { liveProviders[tag] = rows }

    /// The pane that provides the live source called `source`: the one, in the frame or
    /// in what is shown in it, that says it as its "live" name.
    func publisher(of source: String) -> JSON? {
        func walk(_ pane: JSON) -> JSON? {
            if pane["live"]?.string == source, !pane.tag.isEmpty { return pane }
            return pane.children.lazy.compactMap(walk).first
        }
        return tree?.root.flatMap(walk) ?? frameTree?.root.flatMap(walk)
    }

    /// A live source's rows as they are now: what the application published under the
    /// name, else what the port answers for the component that provides it; none where
    /// nothing does (or `source` is nil: a pane that follows nothing).
    func rows(of source: String?) -> [[JSON]] {
        guard let source else { return [] }
        if let rows = published(source) { return rows }
        guard let pane = publisher(of: source),
            let provider = liveProviders[pane.tag] ?? Session.ownProviders[pane.tag]
        else { return [] }
        return provider(self, pane) ?? []
    }

    /// The keys a live source names now — its rows' first column — in the rows' order
    /// (the most particular first, of what is being shown): what a follower marks its
    /// own rows by.
    func followed(_ source: String?) -> [String] {
        rows(of: source).compactMap { row in
            switch row.first {
            case .string(let s): return s
            case .number(let n): return JSON.number(n).serialized
            default: return nil
            }
        }
    }

    /// Whether a follower's row, called `key`, is one the live source names now.
    func follows(_ source: String?, _ key: String?) -> Bool {
        guard let source, let key else { return false }
        return followed(source).contains(key)
    }

    /// Of a follower's entries — each called `key` by the live source it `follows` — the
    /// one for what is shown: the entry the followed source names, the first of the
    /// source's rows (the most particular) that one of them is called by — as the
    /// browser marks a follower's rows (`co.fwoar.moldable.live/publish!`). An entry that
    /// follows nothing is never it; no address is compared. -> its index, or nil.
    func marked(among entries: [(key: String?, follows: String?)]) -> Int? {
        var asked = Set<String>()
        for entry in entries {
            guard let source = entry.follows, asked.insert(source).inserted else { continue }
            for key in followed(source) {
                if let at = entries.firstIndex(where: { $0.follows == source && $0.key == key }) { return at }
            }
        }
        return nil
    }

    /// What is being shown, as the frame's router provides it: the core's to say, of the
    /// address shown and the frame's route table (`co.fwoar.moldable-native.loop/current`).
    /// None before anything is shown, or where there is no frame to route by.
    var currentRows: [[JSON]] { can.current }

    /// The framework's own components that provide live data, as this port answers for
    /// each: the router (what is being shown), the scroll observer (the heading being
    /// read, of those it watches), the commands (those of the table in force that take
    /// a place in a toolbar).
    internal static let ownProviders: [String: LiveProvider] = [
        "router": { session, _ in session.currentRows },
        "scroll-observer": { session, pane in
            guard let reading = session.reading else { return nil }
            let watched = (pane["ids"]?.array ?? []).compactMap(\.string)
            return watched.isEmpty || watched.contains(reading) ? [[.string(reading)]] : nil
        },
        "commands": { session, _ in session.tableToolbar },
    ]

    /// The commands of the table in force that take a place in a toolbar, as the core
    /// has them (`co.fwoar.moldable-native.loop/toolbar`: by group, the frame's own last,
    /// and in each by their order) -> [[command, group, label, title, symbol, gated, key, other-key] ...].
    internal var tableToolbar: [[JSON]]? { can.toolbar }

    /// The commands that take a place in a toolbar now: the rows of the frame's
    /// `:commands` component's live `:toolbar` — what a `:toolbar` follows in a browser —
    /// asked as any live source's are (`rows(of:)`: what the application says for it,
    /// else the core's answer for the table in force). A port makes its platform's
    /// toolbar of these and sorts or groups nothing itself. Where no pane provides them
    /// (nothing is drawn in a frame yet), they are the core's for the table in force.
    var toolbarRows: [[JSON]] {
        func walk(_ pane: JSON) -> String? {
            if pane.tag == "commands", let live = pane["live"]?.string { return live }
            return pane.children.lazy.compactMap(walk).first
        }
        if let source = tree?.root.flatMap(walk) ?? frameTree?.root.flatMap(walk) { return rows(of: source) }
        return tableToolbar ?? []
    }
}

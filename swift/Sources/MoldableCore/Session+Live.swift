import Foundation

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
// and a port makes its platform's toolbar of the same commands, drawing nothing in the
// pane's place.

/// How a port answers for a component that provides live data: the session and the
/// component's pane -> the rows now, or nil where it has none to say.
public typealias LiveProvider = @MainActor (Session, JSON) -> [[JSON]]?

public extension Session {
    /// Say a live source's rows (the application's own: what nothing here can work out),
    /// or take them back (nil): whatever follows the source is drawn again.
    func publish(_ source: String, _ rows: [[JSON]]?) {
        if published[source] != rows { published[source] = rows }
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
        if let rows = published[source] { return rows }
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

    /// Of a follower's entries — each going to an address, called `key` by the source
    /// it `follows` — the one for what is shown: the entry whose address is the very one
    /// shown; else the entry the followed source names, the first of the source's rows
    /// (the most particular) that one of them is called by. -> its index, or nil.
    func marked(among entries: [(address: String, key: String?, follows: String?)]) -> Int? {
        let shown = address?.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init)
        if let shown, let at = entries.firstIndex(where: { $0.address == shown }) { return at }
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
    var currentRows: [[JSON]] {
        guard let address, let frame, let table = commandTable,
            let path = (try? core.parseAddress(address))?["path"]?.string
        else { return [] }
        // kept until the tree shown changes: a follower asks at every drawing
        let asked = "live/current " + path
        if let kept = answers[asked]?.array { return kept.compactMap(\.array) }
        guard let rows = try? core.current(table: table, frame: frame, path: path) else { return [] }
        answers[asked] = .array(rows.map(JSON.array))
        return rows
    }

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
        "commands": { session, _ in
            guard let table = session.commandTable else { return nil }
            return try? session.core.toolbar(table: table)
        },
    ]
}

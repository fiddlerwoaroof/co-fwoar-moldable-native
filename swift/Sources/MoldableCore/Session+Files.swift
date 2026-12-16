import Foundation

/// A file a `:files` gadget holds: its name and what was read of it when it was chosen
/// (a file outside the app's own is readable only while it is being chosen).
public struct HeldFile: Equatable, Sendable {
    public let name: String
    public let bytes: Data
    public init(name: String, bytes: Data) {
        self.name = name
        self.bytes = bytes
    }
}

// What a `:files` gadget holds (co.fwoar.moldable.files): the files themselves are the
// port's, kept under the gadget's live name; what the gadget gives a command is their
// names, one a line — the live value a view that accepts the command reads. An effect
// takes the files of the gadget its command's view names (`accepted`), by its live name.
public extension Session {
    /// Hold files chosen in a `:files` gadget (`live`, the name its names are read
    /// under): one of the same name is taken in place of the one held, and the gadget
    /// then holds their names, one a line.
    func hold(files: [HeldFile], under live: String) {
        let fresh = Set(files.map(\.name))
        let held = (heldFiles[live] ?? []).filter { !fresh.contains($0.name) } + files
        heldFiles[live] = held
        setLive(live, held.map(\.name).joined(separator: "\n"))
    }

    /// Let go of the files a gadget holds (`live`) that were given to what took them
    /// (`sent`): one held in place of a file sent meanwhile is kept.
    func releaseFiles(_ live: String, sent: [HeldFile]) {
        let left = (heldFiles[live] ?? []).filter { !sent.contains($0) }
        heldFiles[live] = left.isEmpty ? nil : left
        setLive(live, left.map(\.name).joined(separator: "\n"))
    }

    /// What is cleared as a UI is arrived at afresh (not the one shown, drawn again): each
    /// view in it that accepts its command where it stands starts empty — what of it is
    /// cleared is the core's decision (`acceptedClears`, "shown"), over the acceptors and
    /// fields its buttons name (`clears`).
    internal func startingClears(_ tree: PaneTree) async -> Clearing {
        var clears: [String] = []
        func walk(_ node: JSON) {
            switch node {
            case .array(let items): items.forEach(walk)
            case .object(let o):
                if let named = o["clears"]?.array { clears += named.compactMap(\.string) }
                o.values.forEach(walk)
            default: break
            }
        }
        tree.root.map(walk)
        return await clearing("shown", clears, given: heldFiles)
    }

    private func clearing(_ outcome: String, _ clears: [String], given: [String: [HeldFile]]) async -> Clearing {
        let held = given.mapValues { $0.map(\.name) }
        let typed = live
        let said = try? await room.ask { try $0.acceptedClears(outcome: outcome, clears: clears, held: held) }
        return Clearing(said: said, given: given, typed: typed)
    }

    /// Let go of what every files view holds.
    func forgetHeldFiles() {
        for live in heldFiles.keys.sorted() { setLive(live, "") }
        heldFiles = [:]
    }

    /// Run a command a view accepts where it stands, by its own button: given that it was
    /// accepted (no sheet asks), with where the view holds each argument (`reads`,
    /// argument -> live name) known to its effects while it begins (`accepted`). What of
    /// the view is cleared once it ends is the core's decision (`acceptedClears`): done
    /// — run, and no effect refused it (`refuse`) — the files its acceptors (`clears`, the
    /// live names of its acceptors and fields) held as it began and what was typed;
    /// otherwise nothing.
    func run(_ command: JSON, acceptedAt reads: [String: String], clears: [String] = []) async {
        acceptances += 1
        let mine = Accepted(id: acceptances, reads: reads)
        var given: [String: [HeldFile]] = [:]
        for live in Set(clears) { if let files = heldFiles[live], !files.isEmpty { given[live] = files } }
        let typed = live
        // (known from when its turn comes: one accepted before it has its own effects first)
        let ran = await run { _ in
            accepted = mine
            return Issued(command: command, given: ["moldable/accepted": true])
        }
        if accepted == mine { accepted = nil }
        let refused = refusals.remove(mine.id) != nil
        let outcome = ran && !refused && asking == nil ? "done" : "not done"
        var clearing = await clearing(outcome, clears, given: given)
        clearing.typed = typed
        clear(clearing)
    }

    /// Do what the core said to clear: let go of the files it names (of those given: what
    /// was chosen since stays), and empty the values of the rest (one a files view holds
    /// files under again is left to say them, and what was typed since it was sent stays).
    internal func clear(_ clearing: Clearing) {
        for (live, names) in clearing.said?["release"]?.object ?? [:] {
            let named = Set((names.array ?? []).compactMap(\.string))
            releaseFiles(live, sent: (clearing.given[live] ?? []).filter { named.contains($0.name) })
        }
        for live in (clearing.said?["clear"]?.array ?? []).compactMap(\.string)
        where heldFiles[live] == nil && held(live) == clearing.typed[live] {
            setLive(live, "")
        }
    }

    /// Say why a command could not be done; one a view accepted where it stands
    /// (`accepted`, as the effect read it when it began) leaves the view as it is.
    func refuse(_ text: String, _ accepted: Accepted?) {
        say(text)
        if let accepted { refusals.insert(accepted.id) }
    }
}

/// A command a view accepts where it stands, begun: which (`id`), and where the view
/// holds each argument it gives (argument -> live name).
public struct Accepted: Equatable, Sendable {
    public let id: Int
    public let reads: [String: String]
}

/// What is to be cleared, as the core said: of the files given and what was typed then.
struct Clearing {
    let said: JSON?
    let given: [String: [HeldFile]]
    var typed: [String: String]
}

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

    /// Let go of what every files view holds: an acceptor shown afresh starts empty.
    func forgetHeldFiles() {
        for live in heldFiles.keys.sorted() { setLive(live, "") }
        heldFiles = [:]
    }

    /// Run a command a view accepts where it stands, by its own button: given that it was
    /// accepted (no sheet asks), with where the view holds each argument (`reads`,
    /// argument -> live name) known to its effects while it begins (`accepted`). Done —
    /// no effect refused it, no sheet asks — what the view held is cleared: the files its
    /// acceptors held as it began (what was chosen meanwhile stays) and what was typed.
    func run(_ command: JSON, acceptedAt reads: [String: String]) async {
        acceptances += 1
        let mine = Accepted(id: acceptances, reads: reads)
        var given: [String: [HeldFile]] = [:]
        for live in Set(reads.values) { if let files = heldFiles[live], !files.isEmpty { given[live] = files } }
        accepted = mine
        await run(command, given: ["moldable/accepted": true])
        if accepted == mine { accepted = nil }
        guard refusals.remove(mine.id) == nil, asking == nil else { return }
        for (live, sent) in given.sorted(by: { $0.key < $1.key }) { releaseFiles(live, sent: sent) }
        for live in Set(reads.values).subtracting(given.keys).sorted() where heldFiles[live] == nil {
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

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
// names, one a line — the live value a view that accepts the command reads.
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

    /// What was read of the file of that name, in whichever gadget holds one (the first
    /// by its live name), or nil where none does.
    func heldFile(named name: String) -> Data? {
        for live in heldFiles.keys.sorted() {
            if let file = heldFiles[live]?.first(where: { $0.name == name }) { return file.bytes }
        }
        return nil
    }

    /// Let go of the files a gadget holds (`live`), or of every gadget's: they were given
    /// to what took them.
    func releaseFiles(_ live: String? = nil) {
        for name in live.map({ [$0] }) ?? Array(heldFiles.keys) {
            heldFiles[name] = nil
            setLive(name, "")
        }
    }
}

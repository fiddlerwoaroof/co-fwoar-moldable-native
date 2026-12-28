import Foundation

/// A server's UIs kept on the device, to be read without it: the graph snapshot,
/// the composite components, the listing, and the source of each UI drawn or
/// synced. With them the core makes the same pane trees the server would, over
/// the graph as it was when it was copied.
///
/// One directory per server. What is kept is what the server served to the token
/// that asked; keep the directory as private as that token (it is under the
/// user's Application Support, out of backups' way only if the app says so).
///
/// Read and written from any thread, one at a time (the core asks it for a text as it
/// draws, on its own thread): what is kept in more than one file is written whole under
/// the lock, so two windows copying at once never pair one's graph with the other's version.
/// The main thread reads and writes none of it itself: it asks (`ask`), or leaves what is to
/// be kept to be written (`later`), and both are done on the cache's own queue, in order.
public final class OfflineCache: Sendable {
    public let directory: URL
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "co.fwoar.moldable.copy", qos: .userInitiated)

    public init(directory: URL) {
        self.directory = directory
    }

    /// Read or write off the caller's thread, after whatever was left to be written before.
    public func ask<T: Sendable>(_ body: @escaping @Sendable (OfflineCache) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result { try body(self) }) } }
    }

    /// The same for what cannot fail.
    public func ask<T: Sendable>(_ body: @escaping @Sendable (OfflineCache) -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: body(self)) } }
    }

    /// Have something kept, with nobody waiting for it: written after what was left before it.
    public func later(_ body: @escaping @Sendable (OfflineCache) -> Void) { queue.async { body(self) } }

    /// The directory for a server: Application Support/MoldableKit/<host_port>.
    public static func forServer(_ base: URL) -> OfflineCache {
        let support =
            (try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        let name = [base.host ?? "server", base.port.map(String.init) ?? "", base.path]
            .joined(separator: "_")
            .map { (c: Character) -> Character in c.isLetter || c.isNumber || c == "." || c == "-" ? c : "_" }
        return OfflineCache(directory: support.appendingPathComponent("MoldableKit").appendingPathComponent(String(name)))
    }

    private func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    /// Atomic writes; on iOS also encrypted while the device is locked. (On macOS the
    /// protection option has been seen refused — "operation not permitted" making the
    /// temporary file — in a process where plain atomic writes succeed, so it is asked
    /// for only where it means something.)
    #if os(iOS)
    static let writing: Data.WritingOptions = [.atomic, .completeFileProtection]
    #else
    static let writing: Data.WritingOptions = [.atomic]
    #endif

    private func read(_ name: String) -> Data? {
        let start = ContinuousClock.now
        defer { MainThreadWatch.note("read of the copy", since: start) }
        return lock.withLock { try? Data(contentsOf: url(name)) }
    }

    private func write(_ name: String, _ data: Data) throws { try lock.withLock { try put(name, data) } }

    /// One file written (the lock held).
    private func put(_ name: String, _ data: Data) throws {
        let start = ContinuousClock.now
        defer { MainThreadWatch.note("write of the copy", since: start) }
        try FileManager.default.createDirectory(at: url(name).deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url(name), options: OfflineCache.writing)
    }

    /// A UI's name as a file name (never a path).
    private func documentFile(_ name: String) -> String { "documents/" + safe(name) + ".edn" }

    /// A name as a file name: letters, digits and "-_.:" as they are, anything else (a
    /// slash) as %hex of its UTF-8 bytes.
    private func safe(_ name: String) -> String {
        name.map { c in
            c.isLetter || c.isNumber || "-_.:".contains(c)
                ? String(c) : c.utf8.map { "%" + String($0, radix: 16) }.joined()
        }
        .joined()
    }

    // MARK: what is kept

    public var snapshot: String? { read("graph.json").map { String(decoding: $0, as: UTF8.self) } }
    public func saveSnapshot(_ text: String) throws { try write("graph.json", Data(text.utf8)) }

    /// What a core draws from, as the copy keeps it: the graph, the version it was sent as
    /// (nil where none was given with it) and the components.
    struct Copy: Sendable {
        let snapshot: String
        let version: String?
        let library: [String: String]
    }

    /// What is kept, for a core that may hold it already.
    enum Kept: Sendable {
        case none
        case same
        case changed(Copy)
    }

    /// What is kept, unless it is what a core has `loaded`: a graph kept with no version is
    /// never known to be the same. (Asked for on the cache's queue, `ask`, where a copy being
    /// written is written whole first.)
    func copy(unless loaded: Session.Loaded?) -> Kept {
        guard hasSnapshot else { return .none }
        let (version, library) = (snapshotVersion, library ?? [:])
        if let loaded, let version, loaded.version == version, loaded.library == library { return .same }
        guard let snapshot else { return .none }
        return .changed(Copy(snapshot: snapshot, version: version, library: library))
    }

    /// Whether there is a snapshot (without reading it).
    var hasSnapshot: Bool { FileManager.default.fileExists(atPath: url("graph.json").path) }

    /// The version of the snapshot kept (its ETag), to ask the server for it by: nil when
    /// none was given with it.
    public var snapshotVersion: String? {
        read("graph.version").map { String(decoding: $0, as: UTF8.self) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    /// The snapshot and its version kept: the version cleared first, so one on disk is
    /// always the kept snapshot's.
    public func saveSnapshot(_ text: String, version: String?) throws {
        try lock.withLock {
            try put("graph.version", Data())
            try put("graph.json", Data(text.utf8))
            if let version { try put("graph.version", Data(version.utf8)) }
        }
    }
    /// The snapshot kept is still the server's: copied now, as far as its age goes.
    public func snapshotIsCurrent() {
        lock.withLock {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url("graph.json").path)
        }
    }

    public var library: [String: String]? {
        read("library.json").flatMap { try? JSON.parse($0) }?.object?.compactMapValues(\.string)
    }
    public func saveLibrary(_ sources: [String: String]) throws {
        try write("library.json", Data(JSON.object(sources.mapValues(JSON.string)).serialized.utf8))
    }

    public var listing: [UIEntry]? {
        guard let a = read("listing.json").flatMap({ try? JSON.parse($0) })?.array else { return nil }
        return a.compactMap { u in
            u["name"]?.string.map {
                UIEntry(
                    name: $0,
                    title: u["title"]?.string ?? $0,
                    doc: u["doc"]?.string ?? "",
                    isInternal: u["internal"]?.bool == true
                )
            }
        }
    }
    public func saveListing(_ uis: [UIEntry]) throws {
        let json = JSON.array(
            uis.map {
                var o: [String: JSON] = ["name": .string($0.name), "title": .string($0.title), "doc": .string($0.doc)]
                if $0.isInternal { o["internal"] = .bool(true) }
                return .object(o)
            })
        try write("listing.json", Data(json.serialized.utf8))
    }

    public func source(_ name: String) -> String? {
        read(documentFile(name)).map { String(decoding: $0, as: UTF8.self) }
    }
    public func saveSource(_ name: String, _ text: String) throws { try write(documentFile(name), Data(text.utf8)) }

    /// A frame's pane tree as it was last drawn, and the version of the graph the copy
    /// held then (nil where the copy had none): a launch shows it before anything is
    /// asked, and without the server it stands while the copy's graph is that one.
    public struct KeptFrame: Sendable {
        public let tree: PaneTree
        public let version: String?
    }
    public func frame(_ name: String) -> KeptFrame? {
        guard let json = read(frameFile(name)).flatMap({ try? JSON.parse($0) }), let tree = json["tree"] else { return nil }
        return KeptFrame(tree: PaneTree(tree), version: json["version"]?.string)
    }
    public func saveFrame(_ name: String, _ tree: PaneTree) throws {
        let json: JSON = ["version": snapshotVersion.map(JSON.string) ?? .null, "tree": tree.json]
        try write(frameFile(name), Data(json.serialized.utf8))
    }
    private func frameFile(_ name: String) -> String { "frames/" + safe(name) + ".json" }

    /// What an application keeps beside the UIs, by kind and key (the wiki's pages'
    /// texts: kind "texts", key a ref); a key is a file name, never a path.
    public func kept(_ kind: String, _ key: String) -> String? {
        read(keptFile(kind, key)).map { String(decoding: $0, as: UTF8.self) }
    }
    /// Whether something is kept there, though it cannot be read now (a device locked since it
    /// was started).
    func hasKept(_ kind: String, _ key: String) -> Bool {
        lock.withLock { FileManager.default.fileExists(atPath: url(keptFile(kind, key)).path) }
    }
    public func keep(_ kind: String, _ key: String, _ text: String) throws {
        try write(keptFile(kind, key), Data(text.utf8))
    }

    /// The same, kept as bytes (a raw PDF).
    public func keptData(_ kind: String, _ key: String) -> Data? { read(keptFile(kind, key)) }
    public func keep(_ kind: String, _ key: String, data: Data) throws { try write(keptFile(kind, key), data) }

    private func keptFile(_ kind: String, _ key: String) -> String {
        "kept/" + safe(kind) + "/" + safe(key)
    }

    /// When the graph was last copied.
    public var syncedAt: Date? {
        lock.withLock { (try? FileManager.default.attributesOfItem(atPath: url("graph.json").path))?[.modificationDate] as? Date }
    }

    /// Forget everything kept for this server.
    public func clear() throws {
        try lock.withLock {
            if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        }
    }
}

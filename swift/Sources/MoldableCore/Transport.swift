import Foundation

/// Where pane trees come from. Over HTTP the server makes them; offline (phase 3)
/// the core will, over a cached graph. A transport for Iroh carries the same HTTP.
public protocol Transport: Sendable {
    /// The UIs there are.
    func listing() async throws -> [UIEntry]
    /// One UI's pane tree in a state.
    func panes(name: String, state: JSON) async throws -> PaneTree
    /// The graph snapshot, as JSON text ({db, schema, …}): what the core draws from offline.
    func snapshot() async throws -> String
    /// The composite components: tag -> EDN text.
    func library() async throws -> [String: String]
}

/// A moldable server over HTTP: the framework's own application
/// (`co.fwoar.moldable.run`) or the wiki's — both answer `GET /api/ui` and
/// `GET /api/ui/<name>?format=panes&state=…`. A token, when given, is presented as
/// a Bearer authorization; without one the server grants what it grants anyone
/// (on the loopback, by default, `read`).
public struct HTTPTransport: Transport {
    public struct Refused: Error, CustomStringConvertible {
        public var status: Int
        public var message: String
        public var description: String { "\(status): \(message)" }
    }

    public var base: URL
    public var token: String?

    public init(base: URL, token: String? = nil) {
        self.base = base
        self.token = token
    }

    private func fetch(_ path: String, _ query: [URLQueryItem] = []) async throws -> Data {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.path = (parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path) + path
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let json = (try? JSON.parse(data)) ?? .null
            throw Refused(status: status, message: json["error"]?.string ?? String(decoding: data.prefix(200), as: UTF8.self))
        }
        return data
    }

    private func get(_ path: String, _ query: [URLQueryItem] = []) async throws -> JSON {
        try JSON.parse(try await fetch(path, query))
    }

    /// `GET /graph.json`: served to a token that may read the whole graph.
    public func snapshot() async throws -> String {
        String(decoding: try await fetch("/graph.json"), as: UTF8.self)
    }

    public func library() async throws -> [String: String] {
        (try await get("/api/ui")["library"]?.object ?? [:]).compactMapValues(\.string)
    }

    public func listing() async throws -> [UIEntry] {
        (try await get("/api/ui")["uis"]?.array ?? []).compactMap { ui in
            ui["name"]?.string.map { UIEntry(name: $0, title: ui["title"]?.string ?? $0, doc: ui["doc"]?.string ?? "") }
        }
    }

    public func panes(name: String, state: JSON) async throws -> PaneTree {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? name
        return PaneTree(try await get("/api/ui/\(encoded)", [URLQueryItem(name: "format", value: "panes"),
                                                             URLQueryItem(name: "state", value: state.serialized)]))
    }
}

/// Pane trees made on the device by the core, over a graph it was given: no server.
/// (Phase 3's offline reading; here it serves tests and previews.)
public final class LocalTransport: Transport, @unchecked Sendable {
    private let core: Core
    private let documents: [String: (title: String, source: String)]
    private let graph: String
    private let components: [String: String]
    private let lock = NSLock()

    /// `documents`: name -> (title, EDN text). `snapshot` and `library` are what it
    /// gives a session that syncs from it (the core is given them by its maker).
    public init(core: Core, documents: [String: (title: String, source: String)],
                snapshot: String = "{}", library: [String: String] = [:]) {
        self.core = core
        self.documents = documents
        self.graph = snapshot
        self.components = library
    }

    public func snapshot() async throws -> String { graph }
    public func library() async throws -> [String: String] { components }

    public func listing() async throws -> [UIEntry] {
        documents.map { UIEntry(name: $0.key, title: $0.value.title) }.sorted { $0.name < $1.name }
    }

    public func panes(name: String, state: JSON) async throws -> PaneTree {
        guard let doc = documents[name] else { throw Core.Failure(description: "no UI called \(name)") }
        var tree = try lock.withLock { try core.panes(source: doc.source, state: state) }
        tree.source = doc.source
        return tree
    }
}

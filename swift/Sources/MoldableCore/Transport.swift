import Foundation

/// Where pane trees come from. Over HTTP the server makes them; offline (phase 3)
/// the core will, over a cached graph. A transport for Iroh carries the same HTTP.
public protocol Transport: Sendable {
    /// The UIs there are.
    func listing() async throws -> [UIEntry]
    /// One UI's pane tree in a state.
    func panes(name: String, state: JSON) async throws -> PaneTree
    /// The same, drawn again for a port that holds panes of an earlier drawing (`known`:
    /// {uid token}, `PaneTree.tokens`): a server that keeps output records leaves those
    /// out (`{"uid" "token" "reuse": true}`), and the caller puts them back
    /// (`PaneTree.reusing`). Where nothing leaves any out, it is the whole tree.
    func panes(name: String, state: JSON, known: JSON) async throws -> PaneTree
    /// One view of an object apart from its UI, which an inspector left pending: what the
    /// core asks for it (`Core.viewAsked`'s "request": {"path" "body"}) -> the answer,
    /// which the core makes the pane of.
    func view(_ asked: JSON) async throws -> JSON
    /// Which of a UI's tested translators (a `:when` or a `:value` query) apply to which
    /// of the objects shown -> {id {object answer}}, asked of the server's graph as it
    /// is now (`POST /api/ui-applicable`); nil where the transport has nothing to ask
    /// (the session then asks the core, over its copy).
    func applicable(name: String, objects: [String]) async throws -> JSON?
    /// The same, said the state the UI is in ({slot value}): the answer then also says
    /// which of its commands that have a `:when` apply in it, under "commands" ({name
    /// true}) — over the graph as it is now, where the tree came with the answer of
    /// when it was drawn. A transport that does not say the state answers as above.
    func applicable(name: String, objects: [String], state: JSON) async throws -> JSON?
    /// The graph snapshot, as JSON text ({db, schema, …}): what the core draws from offline.
    func snapshot() async throws -> String
    /// The snapshot unless the version held is still the server's -> its text (nil:
    /// unchanged) and its version (nil: the server gives none).
    func snapshot(holding version: String?) async throws -> (text: String?, version: String?)
    /// The composite components: tag -> EDN text.
    func library() async throws -> [String: String]
    /// The view that :accepts a command, as a pane tree for a sheet (with "title" and
    /// "args"), given the arguments it already has: nil where no view accepts it.
    /// `asking` is what the command loop said it lacks ({"doc" "args" [{"arg" "type"}]}):
    /// given it, a command no view accepts has the sheet its signature makes.
    func acceptPanes(command: String, supplied: JSON, asking: JSON?) async throws -> JSON?
    /// Ask the server to write something (an application's own route: a note filed) ->
    /// its answer. A transport with no server to write to refuses.
    func write(_ path: String, _ body: JSON) async throws -> JSON
    /// The same with headers of the request's own (a view's change: `Moldable-Scope`,
    /// the object the server narrows the token to). A transport that cannot send them
    /// refuses, rather than write without them.
    func write(_ path: String, _ body: JSON, headers: [String: String]) async throws -> JSON
    /// Ask the server for something an application reads beyond its UIs (a page's
    /// source, to edit) -> its answer.
    func read(_ path: String, _ query: [URLQueryItem]) async throws -> JSON
    /// A file of the server's as it is, its bytes (a raw PDF, to draw natively). A
    /// transport with no server refuses.
    func bytes(_ path: String, _ query: [URLQueryItem]) async throws -> Data
    /// Send the server a file's bytes as they are (an upload) -> its answer.
    func upload(_ path: String, _ query: [URLQueryItem], _ bytes: Data) async throws -> JSON
    /// Post a JSON body to a route that answers with Server-Sent Events -> each event's
    /// data as it arrives (a question's answer, streamed).
    func stream(_ path: String, _ body: JSON) async throws -> AsyncThrowingStream<JSON, Error>
    /// Ready what the next request would otherwise wait on (a connection), now.
    func warm() async
    /// Every UI's source in one answer (name -> EDN text), or nil where the server does
    /// not give them so (each is then asked for with its tree).
    func sources() async throws -> [String: String]?
    /// One request of the server's as a browser would make it — any method, path, query
    /// (as written, percent-encoded), headers and body -> its answer, whatever its status,
    /// headers and all: what a web view showing the server's HTML is answered from, by the
    /// same carrier and under the same token as everything else. A transport with no
    /// server refuses.
    func answer(_ asked: ServerRequest) async throws -> HTTPAnswer
    /// The same, its answer as it arrives: the head once it has come, the body in the
    /// pieces it comes in — what a web view is given, so that a page's stream of events
    /// (`/api/follow`, an answer being written) reaches it as it goes, not at its end.
    /// Stopped reading, the request is stopped. A transport that has no answer but a
    /// whole one hands that over in one piece.
    func arriving(_ asked: ServerRequest) async throws -> HTTPArriving
}

/// A request of the server's, said without where the server is: a transport knows that.
public struct ServerRequest: Sendable, Equatable {
    public var method: String
    /// The path from the server's root, percent-encoded as it is written in an address.
    public var path: String
    /// The query as written (percent-encoded, no "?"), or nil.
    public var query: String?
    public var headers: [String: String]
    public var body: Data?

    public init(method: String = "GET", path: String, query: String? = nil, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }
}

/// What a transport with nowhere to write answers a write.
public struct NotWritable: Error, CustomStringConvertible {
    public var description: String { "no server here: this needs the server" }
}

extension Transport {
    public func warm() async {}
    public func snapshot(holding version: String?) async throws -> (text: String?, version: String?) {
        (try await snapshot(), nil)
    }
    public func sources() async throws -> [String: String]? { nil }
    public func panes(name: String, state: JSON, known: JSON) async throws -> PaneTree {
        try await panes(name: name, state: state)
    }
    public func view(_ asked: JSON) async throws -> JSON {
        try await write(asked["path"]?.string ?? "", asked["body"] ?? [:])
    }
    public func applicable(name: String, objects: [String]) async throws -> JSON? { nil }
    public func applicable(name: String, objects: [String], state: JSON) async throws -> JSON? {
        try await applicable(name: name, objects: objects)
    }
    /// Where nothing draws the accepting view, a sheet asks with a field for each argument.
    public func acceptPanes(command: String, supplied: JSON, asking: JSON?) async throws -> JSON? { nil }
    public func write(_ path: String, _ body: JSON) async throws -> JSON { throw NotWritable() }
    public func write(_ path: String, _ body: JSON, headers: [String: String]) async throws -> JSON {
        guard headers.isEmpty else { throw NotWritable() }
        return try await write(path, body)
    }
    public func read(_ path: String, _ query: [URLQueryItem]) async throws -> JSON { throw NotWritable() }
    public func bytes(_ path: String, _ query: [URLQueryItem]) async throws -> Data { throw NotWritable() }
    public func upload(_ path: String, _ query: [URLQueryItem], _ bytes: Data) async throws -> JSON { throw NotWritable() }
    public func stream(_ path: String, _ body: JSON) async throws -> AsyncThrowingStream<JSON, Error> { throw NotWritable() }
    public func answer(_ asked: ServerRequest) async throws -> HTTPAnswer { throw NotWritable() }
    public func arriving(_ asked: ServerRequest) async throws -> HTTPArriving {
        HTTPArriving(whole: try await answer(asked))
    }
}

/// Server-Sent Events, read: each `data:` line's JSON, as the lines arrive.
public func serverSentEvents(_ lines: AsyncThrowingStream<String, Error>) -> AsyncThrowingStream<JSON, Error> {
    AsyncThrowingStream { c in
        let task = Task {
            do {
                for try await line in lines where line.hasPrefix("data:") {
                    let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if let event = try? JSON.parse(Data(data.utf8)) { c.yield(event) }
                }
                c.finish()
            } catch {
                c.finish(throwing: error)
            }
        }
        c.onTermination = { _ in task.cancel() }
    }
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
    /// How a request travels: the network by default; MoldableIroh's over Iroh.
    public var exchange: any HTTPExchange
    /// What the application asks to come with every pane tree, beyond the tree (the
    /// wiki's `texts=1`); it arrives in the tree's `extras`.
    public var panesQuery: [URLQueryItem] = []
    /// What the application asks to come with one tree in particular, given its UI's name
    /// and state (the wiki's: the version of a page's text it holds already).
    public var panesQueryFor: (@Sendable (String, JSON) -> [URLQueryItem])?
    /// Whether trees are asked for as output records (`tokens=1`: each pane that can be
    /// kept says its uid and token), so one drawn again is sent without the panes still
    /// held. A server that does not know the parameter sends its trees as it always did.
    public var keepsPanes = true

    public init(base: URL, token: String? = nil, exchange: any HTTPExchange = URLSessionExchange()) {
        self.base = base
        self.token = token
        self.exchange = exchange
    }

    private func fetch(
        _ path: String, _ query: [URLQueryItem] = [], method: String = "GET",
        body: Data? = nil, token presented: String? = nil, type: String = "application/json",
        headers: [String: String] = [:]
    ) async throws -> Data {
        var request = try request(path, query, method: method, body: body.map { ($0, type) }, token: presented)
        // (the request's own headers: never the carrier's, nor the authorization)
        let carriers: Set<String> = ["authorization", "host", "connection", "content-length", "content-type", "cookie"]
        for (name, value) in headers where !carriers.contains(name.lowercased()) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (status, data) = try await exchange.send(request)
        guard status == 200 else {
            let json = (try? JSON.parse(data)) ?? .null
            throw Refused(status: status, message: json["error"]?.string ?? String(decoding: data.prefix(200), as: UTF8.self))
        }
        return data
    }

    /// The request for a path of the server, with the token presented.
    private func request(
        _ path: String, _ query: [URLQueryItem], method: String, body: (Data, String)?, token presented: String?
    ) throws -> URLRequest {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.path = (parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path) + path
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        if let (bytes, type) = body {
            request.httpBody = bytes
            request.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        if let token = presented ?? token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// GET a path -> its JSON answer (what an application asks of its server beyond the
    /// UIs: the wiki's search).
    public func get(_ path: String, _ query: [URLQueryItem] = []) async throws -> JSON {
        try JSON.parse(try await fetch(path, query))
    }

    /// POST a JSON body -> the JSON answer; `token`, when given, is presented instead of
    /// the transport's own (a pairing token, for the one request it is good for).
    public func post(_ path: String, _ body: JSON, token: String? = nil) async throws -> JSON {
        try JSON.parse(try await fetch(path, method: "POST", body: Data(body.serialized.utf8), token: token))
    }

    public func write(_ path: String, _ body: JSON) async throws -> JSON { try await post(path, body) }
    /// POST a JSON body with headers of its own -> the JSON answer: what carries a view's
    /// change (`Moldable-Scope`), over the network or Iroh alike (the exchange's).
    public func write(_ path: String, _ body: JSON, headers: [String: String]) async throws -> JSON {
        try JSON.parse(try await fetch(path, method: "POST", body: Data(body.serialized.utf8), headers: headers))
    }
    public func read(_ path: String, _ query: [URLQueryItem]) async throws -> JSON { try await get(path, query) }

    public func bytes(_ path: String, _ query: [URLQueryItem]) async throws -> Data { try await fetch(path, query) }

    public func stream(_ path: String, _ body: JSON) async throws -> AsyncThrowingStream<JSON, Error> {
        var request = try request(path, [], method: "POST", body: (Data(body.serialized.utf8), "application/json"), token: nil)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (status, lines) = try await exchange.lines(request)
        guard status == 200 else {
            var said = ""
            for try await line in lines { said += line }
            let json = (try? JSON.parse(Data(said.utf8))) ?? .null
            throw Refused(status: status, message: json["error"]?.string ?? String(said.prefix(200)))
        }
        return serverSentEvents(lines)
    }
    public func upload(_ path: String, _ query: [URLQueryItem], _ bytes: Data) async throws -> JSON {
        try JSON.parse(try await fetch(path, query, method: "POST", body: bytes, type: "application/octet-stream"))
    }

    /// The request as the server is asked it: under the base's path, the transport's token
    /// presented — never one the page names — and no header that is the carrier's to set.
    func request(for asked: ServerRequest) -> URLRequest {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        let under = parts.percentEncodedPath.hasSuffix("/") ? String(parts.percentEncodedPath.dropLast()) : parts.percentEncodedPath
        parts.percentEncodedPath = under + (asked.path.hasPrefix("/") ? asked.path : "/" + asked.path)
        parts.percentEncodedQuery = asked.query
        var request = URLRequest(url: parts.url ?? base)
        request.httpMethod = asked.method
        request.httpBody = asked.body
        let carriers: Set<String> = ["authorization", "host", "connection", "content-length", "accept-encoding", "cookie"]
        for (name, value) in asked.headers where !carriers.contains(name.lowercased()) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    public func answer(_ asked: ServerRequest) async throws -> HTTPAnswer {
        try await exchange.respond(request(for: asked))
    }

    public func arriving(_ asked: ServerRequest) async throws -> HTTPArriving {
        try await exchange.arriving(request(for: asked))
    }

    public func warm() async { await exchange.warm() }

    /// `GET /api/ui?sources=1`: nil where the server leaves them out (one that does not
    /// know the parameter).
    public func sources() async throws -> [String: String]? {
        try await get("/api/ui", [URLQueryItem(name: "sources", value: "1")])["sources"]?.object?.compactMapValues(\.string)
    }

    /// `GET /graph.json`: served to a token that may read the whole graph.
    public func snapshot() async throws -> String {
        String(decoding: try await fetch("/graph.json"), as: UTF8.self)
    }

    /// `GET /graph.json` with If-None-Match: the copy is the one place it is kept, so it
    /// is not kept again by a carrier that keeps answers (`RevalidatingExchange`).
    public func snapshot(holding version: String?) async throws -> (text: String?, version: String?) {
        var asked = try request("/graph.json", [], method: "GET", body: nil, token: nil)
        asked.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let version { asked.setValue(version, forHTTPHeaderField: "If-None-Match") }
        let answer = try await exchange.respond(asked)
        if answer.status == 304, version != nil { return (nil, version) }
        guard answer.status == 200 else {
            let json = (try? JSON.parse(answer.body)) ?? .null
            throw Refused(
                status: answer.status,
                message: json["error"]?.string ?? String(decoding: answer.body.prefix(200), as: UTF8.self))
        }
        return (String(decoding: answer.body, as: UTF8.self), answer.headers["etag"])
    }

    public func library() async throws -> [String: String] {
        (try await get("/api/ui")["library"]?.object ?? [:]).compactMapValues(\.string)
    }

    public func listing() async throws -> [UIEntry] {
        // (a part of a browser tool — the designer's frame — is the browser's alone)
        (try await get("/api/ui")["uis"]?.array ?? []).filter { $0["browser"]?.bool != true }.compactMap { ui in
            ui["name"]?.string.map {
                UIEntry(
                    name: $0,
                    title: ui["title"]?.string ?? $0,
                    doc: ui["doc"]?.string ?? "",
                    isInternal: ui["internal"]?.bool == true
                )
            }
        }
    }

    /// `GET /api/ui-accept?format=panes`: 404 where no view accepts the command.
    public func acceptPanes(command: String, supplied: JSON, asking: JSON?) async throws -> JSON? {
        do {
            var query = [
                URLQueryItem(name: "format", value: "panes"),
                URLQueryItem(name: "command", value: command),
                URLQueryItem(name: "args", value: supplied.serialized),
            ]
            if let specs = Core.specs(of: asking) {
                query.append(URLQueryItem(name: "specs", value: specs.serialized))
                if let doc = asking?["doc"]?.string { query.append(URLQueryItem(name: "doc", value: doc)) }
                // the document the command is run in: its own types are read from it
                if let ui = asking?["ui"]?.string { query.append(URLQueryItem(name: "ui", value: ui)) }
            }
            return try await get("/api/ui-accept", query)
        } catch let refused as Refused where refused.status == 404 {
            return nil
        }
    }

    public func panes(name: String, state: JSON) async throws -> PaneTree {
        let encoded =
            name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? name
        return PaneTree(
            try await get(
                "/api/ui/\(encoded)",
                [
                    URLQueryItem(name: "format", value: "panes"),
                    URLQueryItem(name: "state", value: state.serialized),
                ] + (keepsPanes ? [URLQueryItem(name: "tokens", value: "1")] : []) + panesQuery
                    + (panesQueryFor?(name, state) ?? [])))
    }

    /// `POST /api/ui-panes` with the tokens held: the tree without the panes they name.
    public func panes(name: String, state: JSON, known: JSON) async throws -> PaneTree {
        guard keepsPanes, known.object?.isEmpty == false else { return try await panes(name: name, state: state) }
        let body: JSON = ["name": .string(name), "state": state, "known": known]
        return PaneTree(
            try JSON.parse(
                try await fetch(
                    "/api/ui-panes", panesQuery + (panesQueryFor?(name, state) ?? []), method: "POST",
                    body: Data(body.serialized.utf8))))
    }

    /// The view's data as the core asks for it, with what the application asks to come
    /// with every tree (the wiki's texts: what is kept to draw the view again offline).
    public func view(_ asked: JSON) async throws -> JSON {
        let body = asked["body"] ?? [:]
        return try JSON.parse(
            try await fetch(
                asked["path"]?.string ?? "",
                panesQuery + (panesQueryFor?(body["name"]?.string ?? "", body["state"] ?? [:]) ?? []),
                method: "POST", body: Data(body.serialized.utf8)))
    }

    /// `POST /api/ui-applicable`: the server's answer, over the graph as it is now.
    public func applicable(name: String, objects: [String]) async throws -> JSON? {
        try await post("/api/ui-applicable", ["name": .string(name), "objects": .array(objects.map(JSON.string))])
    }

    /// The same with the state the UI is in: the commands that say `:when` are answered too.
    public func applicable(name: String, objects: [String], state: JSON) async throws -> JSON? {
        try await post(
            "/api/ui-applicable",
            ["name": .string(name), "objects": .array(objects.map(JSON.string)), "state": .object(state.object ?? [:])])
    }
}

/// Pane trees made on the device by the core, over a graph it was given: no server.
/// (Phase 3's offline reading; here it serves tests and previews.)
public final class LocalTransport: Transport {
    private let core: CoreRoom
    private let documents: [String: (title: String, source: String)]
    private let graph: String
    private let components: [String: String]

    /// `documents`: name -> (title, EDN text). `snapshot` and `library` are what it
    /// gives a session that syncs from it (the core is given them by its maker).
    public init(
        core: sending Core, documents: [String: (title: String, source: String)],
        snapshot: String = "{}", library: [String: String] = [:]
    ) {
        self.core = CoreRoom(core)
        self.documents = documents
        self.graph = snapshot
        self.components = library
    }

    public func snapshot() async throws -> String { graph }
    public func library() async throws -> [String: String] { components }

    public func listing() async throws -> [UIEntry] {
        documents.map { UIEntry(name: $0.key, title: $0.value.title) }.sorted { $0.name < $1.name }
    }

    /// The accepting view, drawn by the core over the graph it was given.
    public func acceptPanes(command: String, supplied: JSON, asking: JSON?) async throws -> JSON? {
        // (the document the command is run in, as the server reads it from `ui`: its own types)
        let source = (asking?["ui"]?.string).flatMap { documents[$0]?.source }
        return try await core.ask { try $0.acceptPanes(command: command, supplied: supplied, asking: asking, source: source) }
    }

    /// The document's tested translators, answered by the core over the graph it was given.
    public func applicable(name: String, objects: [String]) async throws -> JSON? {
        guard let doc = documents[name] else { return nil }
        return try await core.ask { try $0.applicable(source: doc.source, objects: objects) }
    }

    public func applicable(name: String, objects: [String], state: JSON) async throws -> JSON? {
        guard let doc = documents[name] else { return nil }
        return try await core.ask { try $0.applicable(source: doc.source, objects: objects, state: state) }
    }

    /// The view made by the core over the graph it was given, as the server would answer
    /// with one whose data cannot be sent ({"view"}).
    public func view(_ asked: JSON) async throws -> JSON {
        let body = asked["body"] ?? [:]
        let name = body["name"]?.string ?? ""
        guard let doc = documents[name] else { throw Core.Failure(description: "no UI called \(name)") }
        let drawn: JSON = ["name": .string(name), "state": body["state"] ?? [:], "source": .string(doc.source)]
        let pending = (body.object ?? [:]).filter { ["object", "view", "type"].contains($0.key) }
        let made = try await core.ask { try $0.viewDrawn(in: drawn, ["pending": .object(pending)]) }
        guard let view = made["view"] else { throw Core.Failure(description: "no such view in \(name)") }
        return ["view": view]
    }

    public func panes(name: String, state: JSON) async throws -> PaneTree {
        guard let doc = documents[name] else { throw Core.Failure(description: "no UI called \(name)") }
        var tree = try await core.ask { try $0.panes(source: doc.source, state: state) }
        tree.source = doc.source
        return tree
    }
}

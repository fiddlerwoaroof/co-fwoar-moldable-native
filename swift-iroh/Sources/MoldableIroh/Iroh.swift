import Foundation
import IrohLib
import MoldableCore
import Security

/// The ALPN the server's `co.fwoar.moldable-native.iroh` accepts.
public let moldableALPN = Data("moldable/http/1".utf8)

/// A server reached over Iroh: its ticket (`wiki pair`'s code holds one), or its bare
/// endpoint id, 64 hexadecimal characters (found by n0's discovery). Either names the
/// server's key, so the connection proves it is talking to that server and no other.
public struct IrohServer: Sendable, Hashable, Codable {
    /// The text as given: a ticket or an id.
    public var text: String

    public struct Invalid: Error, CustomStringConvertible {
        public var description: String
    }

    public init(_ text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard IrohServer.isID(text) || text.hasPrefix("endpoint") else {
            throw Invalid(description: "neither a server's ticket nor its endpoint id")
        }
        self.text = text
        _ = try address()
    }

    static func isID(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// Where to connect.
    public func address() throws -> EndpointAddr {
        if IrohServer.isID(text) {
            return EndpointAddr(id: try EndpointId.fromString(s: text), relayUrl: nil, addresses: [])
        }
        return try EndpointTicket.fromString(str: text).endpointAddr()
    }

    /// The server's endpoint id.
    public var id: String { (try? address().id().description) ?? "" }

    /// The relay the server was at home on when this was written, if it says.
    public var relay: String? { (try? address())?.relayUrl().flatMap { $0.isEmpty ? nil : $0 } }

    /// The same server, reached by way of `relay` (its other addresses kept), or itself
    /// where that is no relay or the one it names already.
    public func via(_ relay: String?) -> IrohServer {
        guard let relay, !relay.isEmpty, relay != self.relay, let addr = try? address(),
            let ticket = try? EndpointTicket.fromAddr(
                addr: EndpointAddr(id: addr.id(), relayUrl: relay, addresses: addr.directAddresses())),
            let server = try? IrohServer(ticket.description)
        else { return self }
        return server
    }
}

/// The relay each server was last reached by way of, kept on the device: a server's home
/// relay may change after its ticket was scanned, and the relay a good connection found
/// is the one to try first next time.
public struct RelayMemory: @unchecked Sendable {
    let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ id: String) -> String { "co.fwoar.moldable.iroh.relay.\(id)" }

    /// The relay the server with this endpoint id was last reached by, or nil.
    public func relay(for id: String) -> String? {
        defaults.string(forKey: key(id)).flatMap { $0.isEmpty ? nil : $0 }
    }

    public func remember(_ relay: String, for id: String) {
        guard !id.isEmpty, !relay.isEmpty else { return }
        defaults.set(relay, forKey: key(id))
    }

    /// The server, by way of the relay it was last reached by, if one is remembered.
    public func reach(_ server: IrohServer) -> IrohServer { server.via(relay(for: server.id)) }
}

/// What `wiki pair` shows as a QR code: the server, and a token that pairs one
/// device, once, for a few minutes.
public struct PairingCode: Sendable {
    public var server: IrohServer
    public var token: String

    public init(_ text: String) throws {
        let json = try JSON.parse(Data(text.utf8))
        guard let ticket = json["ticket"]?.string, let token = json["pair"]?.string, !token.isEmpty else {
            throw IrohServer.Invalid(description: "not a pairing code")
        }
        self.server = try IrohServer(ticket)
        self.token = token
    }
}

/// The device's own key: its identity to every server it pairs with. The endpoint id
/// a server records is its public half; the secret half never leaves the device (the
/// Keychain, this device only — not in a backup, not on another device).
public enum DeviceKey {
    /// The key kept under `service`, made the first time.
    public static func load(service: String = "co.fwoar.moldable.iroh") throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "device-key",
            kSecReturnData as String: true,
        ]
        var out: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data, data.count == 32 {
            return data
        }
        let key = SecretKey.generate().toBytes()
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "device-key",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: key,
        ]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw IrohServer.Invalid(description: "the Keychain refused the device's key (\(status))")
        }
        return key
    }

    /// The endpoint id of a key: what the device shows, for `wiki device add`.
    public static func endpointID(_ key: Data) throws -> String {
        try SecretKey.fromBytes(bytes: key).public().description
    }
}

/// HTTP over Iroh: each request is one bidirectional stream on a connection to the
/// server, written as HTTP/1.1 and finished, its answer read to the end. The
/// connection is made when first needed and made again if it fails.
public actor IrohExchange: HTTPExchange {
    public enum Network: Sendable {
        /// n0's relays and discovery: a server anywhere.
        case n0
        /// Neither: only the addresses a ticket names (a server on this machine, a test).
        case direct
    }

    let server: IrohServer
    let key: Data
    let network: Network
    /// The most an answer may be (a graph snapshot is the largest).
    let limit: UInt32
    /// Told the relay the server is at home on, after a connection is made, when it is not
    /// the one the server's address named.
    let onRelay: (@Sendable (String) -> Void)?
    private var endpoint: Endpoint?
    private var connection: Connection?
    /// Which making of the endpoint and connection is current: advanced each time they are
    /// let go. A request remembers the one it used, so that its failure lets go of that
    /// one only — never of a connection another request has made since.
    private var epoch: UInt64 = 0

    public init(
        server: IrohServer, key: Data, network: Network = .n0, limit: UInt32 = 512 * 1024 * 1024,
        onRelay: (@Sendable (String) -> Void)? = nil
    ) {
        self.server = server
        self.key = key
        self.network = network
        self.limit = limit
        self.onRelay = onRelay
    }

    /// The connection being made, which every request that needs one meanwhile waits on:
    /// requests asked at once (a launch asks several) share one connection, not one each.
    private var making: Task<Connection, Error>?

    func connected() async throws -> Connection {
        if let connection, connection.closeReason() == nil { return connection }
        if let making { return try await making.value }
        let begun = epoch
        let task = Task { try await self.connect() }
        making = task
        defer { if making == task { making = nil } }
        let made = try await task.value
        // let go of while it was being made: not kept
        guard begun == epoch else {
            try? made.close(errorCode: 0, reason: Data("again".utf8))
            throw CancellationError()
        }
        connection = made
        return made
    }

    /// Make the connection now, if there is none, so the first request does not wait on
    /// it (the app calls it as a reader opens and as it comes back to the foreground). A
    /// failure is left for that request to meet.
    public func warm() async {
        _ = try? await connected()
    }

    private func connect() async throws -> Connection {
        let begun = epoch
        let ep: Endpoint
        if let endpoint {
            ep = endpoint
        } else {
            let options =
                switch network {
                case .n0: EndpointOptions(preset: presetN0(), secretKey: key, alpns: [moldableALPN])
                case .direct:
                    EndpointOptions(
                        preset: presetMinimal(), secretKey: key, alpns: [moldableALPN],
                        relayMode: RelayMode.disabled())
                }
            let bound = try await Endpoint.bind(options: options)
            // let go of while it was bound (binding does not stop when asked): closed, or
            // two endpoints would be live with one key
            guard begun == epoch, endpoint == nil else {
                try? await bound.close()
                throw CancellationError()
            }
            ep = bound
            endpoint = ep
        }
        let address = try server.address()
        let made = try await withThrowingTaskGroup(of: Connection.self) { group in
            group.addTask { try await ep.connect(addr: address, alpn: moldableALPN) }
            group.addTask {
                try await Task.sleep(for: Self.connecting)
                throw Unreachable(
                    description: "the server didn't answer over Iroh within \(Int(Self.connecting.components.seconds)) seconds"
                        + " — is `wiki serve --iroh` running, and is its machine online?")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
        if let onRelay {
            let named = address.relayUrl()
            let id = address.id()
            Task {
                if let relay = await ep.remoteAddr(id: id)?.relayUrl(), !relay.isEmpty, relay != named { onRelay(relay) }
            }
        }
        return made
    }

    /// The most making a connection may take before the server is said to be out of
    /// reach (finding it by discovery, then through a relay, takes a few seconds).
    static let connecting: Duration = .seconds(25)

    /// Why a request over Iroh failed, in words.
    public struct Unreachable: Error, CustomStringConvertible {
        public let description: String
    }

    /// Whether a request may be sent again when its answer did not come back: one that
    /// only reads. A write may have reached the server, and is never sent twice.
    static func repeatable(_ request: URLRequest) -> Bool {
        ["GET", "HEAD"].contains((request.httpMethod ?? "GET").uppercased())
    }

    public func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let answer = try await respond(request)
        return (answer.status, answer.body)
    }

    /// A request that failed: on which making of the connection, whether any of it may
    /// have reached the server, and why.
    struct Failed: Error {
        let epoch: UInt64
        let sent: Bool
        let error: Error
    }

    /// What to do once a request has failed.
    enum Next: Equatable {
        /// ask again
        case again
        /// give up
        case fail
    }

    /// After a failure: whether to ask again. Making the connection running out of time
    /// is not asked again (it would only double the wait before the offline copy is
    /// drawn); a request that may have reached the server is asked again only if it only
    /// reads, and once; one that failed before any of it was sent, because another
    /// request let go of the connection it was waiting on, is asked again without
    /// counting — up to `tries` in all.
    static func next(
        after failed: Failed, current: Bool, repeatable: Bool, counted: Int, tries: Int
    ) -> Next {
        if failed.error is Unreachable || tries >= 4 { return .fail }
        if !current && !failed.sent { return .again }
        if failed.sent && !repeatable { return .fail }
        return counted < 1 ? .again : .fail
    }

    public func respond(_ request: URLRequest) async throws -> HTTPAnswer {
        var counted = 0
        var tries = 0
        while true {
            do {
                return try await exchange(request)
            } catch let failed as Failed {
                // the asker gave up: nothing more is asked for it
                if Task.isCancelled { throw CancellationError() }
                tries += 1
                // the connection or the endpoint gone stale (the server restarted; the
                // network changed under it, or iOS suspended the app and closed its
                // sockets): let go of them, if they are still the ones it failed on
                let current = failed.epoch == epoch
                if current { await reset() }
                let next = Self.next(
                    after: failed, current: current, repeatable: Self.repeatable(request), counted: counted,
                    tries: tries)
                if next == .fail {
                    if let unreachable = failed.error as? Unreachable { throw unreachable }
                    throw Unreachable(description: "the server couldn't be reached over Iroh (\(failed.error))")
                }
                if current || failed.sent { counted += 1 }
            }
        }
    }

    /// The connection and the endpoint let go: the next request makes both again.
    private func reset() async {
        epoch &+= 1
        making?.cancel()
        making = nil
        try? connection?.close(errorCode: 0, reason: Data("again".utf8))
        connection = nil
        // no longer the endpoint before it is closed, so nothing made meanwhile uses it
        let closing = endpoint
        endpoint = nil
        try? await closing?.close()
    }

    /// An Iroh `readToEnd` error caused by a response exceeding `limit` is a malformed
    /// response, not a broken connection.
    static func oversized(_ error: any Error, limit: UInt32) -> HTTP1.Malformed? {
        guard let iroh = error as? any IrohErrorProtocol,
            iroh.kind() == .stream,
            iroh.message().localizedCaseInsensitiveContains("too long")
        else { return nil }
        return HTTP1.Malformed(description: "response exceeds size limit (\(limit) bytes)")
    }

    private func exchange(_ asked: URLRequest) async throws -> HTTPAnswer {
        var request = asked
        // answers come compressed (the server's bridge gzips what is asked for so) — but
        // not a stream of events, which is read as it comes
        if request.value(forHTTPHeaderField: "Accept-Encoding") == nil,
            request.value(forHTTPHeaderField: "Accept")?.contains("text/event-stream") != true
        {
            request.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        }
        let start = ContinuousClock.now
        let had = connection.map { $0.closeReason() == nil } ?? false
        let seen = epoch
        let conn: Connection
        do { conn = try await connected() } catch { throw Failed(epoch: seen, sent: false, error: error) }
        let connecting = had ? nil : RequestLog.since(start)
        var sent = false
        let answer: Data
        do {
            let stream = try await conn.openBi()
            sent = true
            try await stream.send().writeAll(buf: HTTP1.encode(request))
            try await stream.send().finish()
            let recv = stream.recv()
            let limit = limit
            do {
                answer = try await Self.whole(
                    reading: { try await recv.readToEnd(sizeLimit: limit) },
                    stop: { try? await recv.stop(errorCode: 0) })
            } catch {
                if let malformed = Self.oversized(error, limit: limit) {
                    try? await recv.stop(errorCode: 0)
                    throw malformed
                }
                throw error
            }
        } catch let malformed as HTTP1.Malformed {
            throw malformed
        } catch {
            throw Failed(epoch: seen, sent: sent, error: error)
        }
        let (status, headers, body) = try HTTP1.decode(answer)
        let path = conn.paths().first(where: \.isSelected)
        RequestLog.record(
            RequestTiming(
                method: request.httpMethod ?? "GET", path: request.url?.path ?? "", status: status,
                bytes: answer.count, total: RequestLog.since(start), connecting: connecting,
                server: RequestLog.serverTiming(headers["server-timing"]),
                route: path.map { $0.isRelay ? "relay" : $0.isIp ? "direct" : "other" },
                // the selected path's own estimate: the connection's rtt() says 0 on any network
                rtt: path.map { Double(max($0.rttMs, $0.stats.rttMs)) },
                window: path.map { Int($0.stats.cwnd) }, detail: RequestLog.detail(of: request)))
        return HTTPAnswer(status: status, headers: headers, body: body)
    }

    /// An answer read whole, `reading` it to its end: the asker giving up stops the
    /// stream (`stop`), so the server stops sending — iroh's reads go on, asked to stop
    /// or not, until the stream ends, and a stream of events may not end for an hour.
    static func whole(
        reading read: @Sendable () async throws -> Data, stop: @escaping @Sendable () async -> Void
    ) async throws -> Data {
        try await withTaskCancellationHandler {
            try await read()
        } onCancel: {
            Task { await stop() }
        }
    }

    /// Close the connection and the endpoint.
    public func close() async {
        epoch &+= 1
        making?.cancel()
        making = nil
        try? connection?.close(errorCode: 0, reason: Data("done".utf8))
        connection = nil
        let closing = endpoint
        endpoint = nil
        try? await closing?.close()
    }
}

extension IrohExchange {
    /// A request whose answer is a stream of events (a question's answer), its lines
    /// handed over as they arrive on the stream. A request none of which was sent — the
    /// connection it would have gone on was stale — is made again on a new one; one
    /// that may have reached the server never is (a question is not asked twice).
    public func lines(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>) {
        var tries = 0
        while true {
            do {
                return try await streamed(request)
            } catch let failed as Failed {
                if Task.isCancelled { throw CancellationError() }
                tries += 1
                if failed.epoch == epoch { await reset() }
                if failed.sent || failed.error is Unreachable || tries >= 3 {
                    if let unreachable = failed.error as? Unreachable { throw unreachable }
                    throw Unreachable(description: "the server couldn't be reached over Iroh (\(failed.error))")
                }
            }
        }
    }

    private func streamed(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>) {
        let start = ContinuousClock.now
        let seen = epoch
        let conn: Connection
        do { conn = try await connected() } catch { throw Failed(epoch: seen, sent: false, error: error) }
        var sent = false
        do {
            let stream = try await conn.openBi()
            sent = true
            try await stream.send().writeAll(buf: HTTP1.encode(request))
            try await stream.send().finish()
            let recv = stream.recv()
            // whoever was reading stopped, or the asker gave up before the head came:
            // the server is told to stop sending
            let stopped: @Sendable () -> Void = { Task { try? await recv.stop(errorCode: 0) } }
            let answer = try await withTaskCancellationHandler {
                try await HTTP1.lines(reading: { try await recv.read(sizeLimit: 64 * 1024) }, stopped: stopped)
            } onCancel: {
                stopped()
            }
            // (timed to the answer's head: the rest comes as the answer is made)
            RequestLog.record(
                RequestTiming(
                    method: request.httpMethod ?? "GET", path: request.url?.path ?? "", status: answer.status,
                    bytes: 0, total: RequestLog.since(start),
                    server: RequestLog.serverTiming(answer.headers["server-timing"]),
                    detail: RequestLog.detail(of: request)))
            return (answer.status, answer.lines)
        } catch let malformed as HTTP1.Malformed {
            throw malformed
        } catch {
            throw Failed(epoch: seen, sent: sent, error: error)
        }
    }
}

extension IrohExchange {
    /// A request's answer as it arrives (what a web view is given): its head, then its
    /// body piece by piece — a stream of events event by event. Made again on a new
    /// connection only where none of it was sent, as `lines` is.
    public func arriving(_ request: URLRequest) async throws -> HTTPArriving {
        var tries = 0
        while true {
            do {
                return try await begun(request)
            } catch let failed as Failed {
                if Task.isCancelled { throw CancellationError() }
                tries += 1
                if failed.epoch == epoch { await reset() }
                if failed.sent || failed.error is Unreachable || tries >= 3 {
                    if let unreachable = failed.error as? Unreachable { throw unreachable }
                    throw Unreachable(description: "the server couldn't be reached over Iroh (\(failed.error))")
                }
            }
        }
    }

    /// An answer read from a stream as it arrives, `read` giving its next bytes: the
    /// asker giving up before the head has come, or the reader of the body letting it go
    /// before its end, stops the stream (`stop`) — iroh's reads are not cancelled, and the
    /// server would go on sending, and making what it sends, until the stream's end.
    static func arriving(
        reading read: @escaping @Sendable () async throws -> Data, stop: @escaping @Sendable () async -> Void
    ) async throws -> HTTPArriving {
        let stopped: @Sendable () -> Void = { Task { await stop() } }
        return try await withTaskCancellationHandler {
            try await HTTP1.arriving(reading: read, stopped: stopped)
        } onCancel: {
            stopped()
        }
    }

    private func begun(_ asked: URLRequest) async throws -> HTTPArriving {
        var request = asked
        // compressed as `respond`'s are: the server's bridge compresses only an answer it
        // has whole (never a stream it writes as it goes), which comes whole either way
        if request.value(forHTTPHeaderField: "Accept-Encoding") == nil,
            request.value(forHTTPHeaderField: "Accept")?.contains("text/event-stream") != true
        {
            request.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        }
        let start = ContinuousClock.now
        let seen = epoch
        let conn: Connection
        do { conn = try await connected() } catch { throw Failed(epoch: seen, sent: false, error: error) }
        var sent = false
        do {
            let stream = try await conn.openBi()
            sent = true
            try await stream.send().writeAll(buf: HTTP1.encode(request))
            try await stream.send().finish()
            let recv = stream.recv()
            let answer = try await Self.arriving(
                reading: { try await recv.read(sizeLimit: 64 * 1024) },
                stop: { try? await recv.stop(errorCode: 0) })
            // (timed to the answer's head: the rest comes as the answer is made)
            RequestLog.record(
                RequestTiming(
                    method: request.httpMethod ?? "GET", path: request.url?.path ?? "", status: answer.status,
                    bytes: 0, total: RequestLog.since(start),
                    server: RequestLog.serverTiming(answer.headers["server-timing"]),
                    detail: RequestLog.detail(of: request)))
            return answer
        } catch let malformed as HTTP1.Malformed {
            throw malformed
        } catch {
            throw Failed(epoch: seen, sent: sent, error: error)
        }
    }
}

public enum IrohTransport {
    /// A transport to a server over Iroh. No token: the server gives a paired
    /// device's requests its own, chosen by the endpoint the connection proves.
    public static func make(
        server: IrohServer, key: Data, network: IrohExchange.Network = .n0,
        onRelay: (@Sendable (String) -> Void)? = nil
    ) -> HTTPTransport {
        HTTPTransport(
            base: URL(string: "http://iroh")!,
            exchange: IrohExchange(server: server, key: key, network: network, onRelay: onRelay))
    }

    /// Pair with the server a code names: present its token, once, to
    /// `POST /api/pair` -> the transport, now paired, and what the server recorded
    /// (`name`, `ops`). The device is never given a token to keep.
    public static func pair(
        _ code: PairingCode, key: Data, name: String,
        network: IrohExchange.Network = .n0
    ) async throws -> (HTTPTransport, JSON) {
        let transport = make(server: code.server, key: key, network: network)
        let recorded = try await transport.post("/api/pair", ["name": .string(name)], token: code.token)
        return (transport, recorded)
    }
}

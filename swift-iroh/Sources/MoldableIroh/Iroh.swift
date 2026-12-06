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
        let task = Task { try await self.connect() }
        making = task
        defer { if making == task { making = nil } }
        let made = try await task.value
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
            ep = try await Endpoint.bind(options: options)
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

    public func respond(_ request: URLRequest) async throws -> HTTPAnswer {
        do {
            return try await exchange(request)
        } catch let unreachable as Unreachable {
            // making the connection ran out of time: asking again would only double the
            // wait before the offline copy is drawn
            await reset()
            throw unreachable
        } catch {
            // the connection or the endpoint itself gone stale (the server restarted; the
            // network changed under it, or iOS suspended the app and closed its sockets):
            // a new endpoint, and — for a request that only reads — once more
            await reset()
            guard Self.repeatable(request) else {
                throw Unreachable(description: "the server couldn't be reached over Iroh (\(error))")
            }
            do {
                return try await exchange(request)
            } catch let unreachable as Unreachable {
                await reset()
                throw unreachable
            } catch {
                await reset()
                throw Unreachable(description: "the server couldn't be reached over Iroh (\(error))")
            }
        }
    }

    /// The connection and the endpoint let go: the next request makes both again.
    private func reset() async {
        making?.cancel()
        making = nil
        try? connection?.close(errorCode: 0, reason: Data("again".utf8))
        connection = nil
        try? await endpoint?.close()
        endpoint = nil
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
        let conn = try await connected()
        let connecting = had ? nil : RequestLog.since(start)
        let stream = try await conn.openBi()
        try await stream.send().writeAll(buf: HTTP1.encode(request))
        try await stream.send().finish()
        let answer = try await stream.recv().readToEnd(sizeLimit: limit)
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

    /// Close the connection and the endpoint.
    public func close() async {
        making?.cancel()
        making = nil
        try? connection?.close(errorCode: 0, reason: Data("done".utf8))
        connection = nil
        try? await endpoint?.close()
        endpoint = nil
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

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
    private var endpoint: Endpoint?
    private var connection: Connection?

    public init(server: IrohServer, key: Data, network: Network = .n0, limit: UInt32 = 512 * 1024 * 1024) {
        self.server = server
        self.key = key
        self.network = network
        self.limit = limit
    }

    func connected() async throws -> Connection {
        if let connection, connection.closeReason() == nil { return connection }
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
        connection = made
        return made
    }

    /// The most making a connection may take before the server is said to be out of
    /// reach (finding it by discovery, then through a relay, takes a few seconds).
    static let connecting: Duration = .seconds(25)

    /// Why a request over Iroh failed, in words.
    public struct Unreachable: Error, CustomStringConvertible {
        public let description: String
    }

    public func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        do {
            return try await exchange(request)
        } catch {
            // the connection or the endpoint itself gone stale (the server restarted; the
            // network changed under it, or iOS suspended the app and closed its sockets):
            // a new endpoint, and once more
            await reset()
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
        try? connection?.close(errorCode: 0, reason: Data("again".utf8))
        connection = nil
        try? await endpoint?.close()
        endpoint = nil
    }

    private func exchange(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let stream = try await connected().openBi()
        try await stream.send().writeAll(buf: HTTP1.encode(request))
        try await stream.send().finish()
        let (status, _, body) = try HTTP1.decode(try await stream.recv().readToEnd(sizeLimit: limit))
        return (status, body)
    }

    /// Close the connection and the endpoint.
    public func close() async {
        try? connection?.close(errorCode: 0, reason: Data("done".utf8))
        connection = nil
        try? await endpoint?.close()
        endpoint = nil
    }
}

public enum IrohTransport {
    /// A transport to a server over Iroh. No token: the server gives a paired
    /// device's requests its own, chosen by the endpoint the connection proves.
    public static func make(server: IrohServer, key: Data, network: IrohExchange.Network = .n0) -> HTTPTransport {
        HTTPTransport(
            base: URL(string: "http://iroh")!,
            exchange: IrohExchange(server: server, key: key, network: network))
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

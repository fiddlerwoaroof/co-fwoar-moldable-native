import XCTest
import IrohLib
import MoldableCore
@testable import MoldableIroh

final class IrohTests: XCTestCase {
    // (none of these binds an endpoint: nothing is asked of the network)

    func testAServerIsNamedByItsTicketOrItsID() throws {
        let key = SecretKey.generate()
        let id = key.public().description
        XCTAssertEqual(try IrohServer(id).id, id)
        let ticket = try EndpointTicket.fromAddr(addr: EndpointAddr(id: key.public(), relayUrl: nil,
                                                                    addresses: ["127.0.0.1:4433"])).description
        let server = try IrohServer(" \(ticket)\n")
        XCTAssertEqual(server.id, id)
        XCTAssertEqual(server.text, ticket)
        XCTAssertThrowsError(try IrohServer("https://wiki.example"))
        XCTAssertThrowsError(try IrohServer(String(repeating: "g", count: 64)))
        XCTAssertThrowsError(try IrohServer("endpointnonsense"))
    }

    func testAPairingCodeHoldsAServerAndAToken() throws {
        let id = SecretKey.generate().public().description
        let code = try PairingCode("{\"ticket\":\"\(id)\",\"pair\":\"wk1_pairing\"}")
        XCTAssertEqual(code.server.id, id)
        XCTAssertEqual(code.token, "wk1_pairing")
        XCTAssertThrowsError(try PairingCode("{\"ticket\":\"\(id)\"}"))
        XCTAssertThrowsError(try PairingCode("not json"))
    }

    func testADevicesIDIsItsKeysPublicHalf() throws {
        let key = SecretKey.generate()
        XCTAssertEqual(try DeviceKey.endpointID(key.toBytes()), key.public().description)
        XCTAssertEqual(try DeviceKey.endpointID(key.toBytes()).count, 64)
    }

    /// A live server, over Iroh: MOLDABLE_IROH_TICKET names one (a ticket with its
    /// direct addresses, or an id, found by n0) that serves this device. The server's
    /// port mapper, and this endpoint's, ask the local router for a mapping: so only
    /// when asked.
    func testALiveServerAnswersOverIroh() async throws {
        guard let ticket = ProcessInfo.processInfo.environment["MOLDABLE_IROH_TICKET"] else {
            throw XCTSkip("MOLDABLE_IROH_TICKET names no server")
        }
        let server = try IrohServer(ticket)
        let key = SecretKey.generate().toBytes()
        let network: IrohExchange.Network = IrohServer.isID(ticket) ? .n0 : .direct
        let exchange = IrohExchange(server: server, key: key, network: network)
        let transport = HTTPTransport(base: URL(string: "http://iroh")!, exchange: exchange)
        // a device the server does not know is refused, and told why
        do {
            _ = try await transport.listing()
            XCTFail("an unpaired device is refused")
        } catch let refused as HTTPTransport.Refused {
            XCTAssertEqual(refused.status, 403)
            XCTAssertTrue(refused.message.contains("not paired"), refused.message)
        }
        // the open path answers, with the token the device brings
        let answer = try await transport.post("/api/pair", ["name": "test"], token: "a-pairing-token")
        XCTAssertEqual(answer["authorization"]?.string, "Bearer a-pairing-token")
        XCTAssertEqual(answer["endpoint"]?.string, try DeviceKey.endpointID(key))
        await exchange.close()
    }
}

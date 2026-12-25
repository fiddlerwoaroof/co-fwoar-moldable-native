import IrohLib
import MoldableCore
import XCTest

@testable import MoldableIroh

/// A stream's receiving side as iroh's behaves: a read is not cancelled when its task
/// is — it goes on until bytes come or the stream is stopped, and then fails.
actor Recv {
    struct Stopped: Error {}
    private var pieces: [Data]
    private var waiting: CheckedContinuation<Data, Error>?
    private(set) var stopped = false

    init(_ texts: [String]) { pieces = texts.map { Data($0.utf8) } }

    func read() async throws -> Data {
        if stopped { throw Stopped() }
        if !pieces.isEmpty { return pieces.removeFirst() }
        return try await withCheckedThrowingContinuation { waiting = $0 }
    }

    /// Everything until the stream's end, which never comes until it is stopped.
    func readToEnd() async throws -> Data {
        var all = Data()
        while true { all.append(try await read()) }
    }

    func stop() {
        stopped = true
        waiting?.resume(throwing: Stopped())
        waiting = nil
    }
}

final class IrohTests: XCTestCase {
    func wait(until recv: Recv) async -> Bool {
        for _ in 0..<300 {
            if await recv.stopped { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// A whole answer given up on (a sheet closed on a page that was still being read)
    /// stops its stream: iroh's `readToEnd` would read on until the server ended it.
    func testAWholeAnswerGivenUpOnStopsItsStream() async throws {
        let recv = Recv(["HTTP/1.1 200 OK\r\n\r\n"])
        let asking = Task { try await IrohExchange.whole(reading: { try await recv.readToEnd() }, stop: { await recv.stop() }) }
        try await Task.sleep(for: .milliseconds(50))
        asking.cancel()
        let stopped = await wait(until: recv)
        XCTAssertTrue(stopped, "the stream is stopped")
        do {
            _ = try await asking.value
            XCTFail("answered")
        } catch {}
    }

    /// An answer as it arrives, given up on before its head has come, stops its stream.
    func testAnArrivingAnswerGivenUpOnBeforeItsHeadStopsItsStream() async throws {
        let recv = Recv(["HTTP/1.1 200 OK\r\nContent-Type: te"])
        let asking = Task { try await IrohExchange.arriving(reading: { try await recv.read() }, stop: { await recv.stop() }) }
        try await Task.sleep(for: .milliseconds(50))
        asking.cancel()
        let stopped = await wait(until: recv)
        XCTAssertTrue(stopped, "the stream is stopped")
    }

    /// Its body let go of before its end (the web view stopped the request) stops it too;
    /// read to its end, it is not stopped.
    func testAnArrivingAnswerLetGoOfStopsItsStream() async throws {
        let recv = Recv(["HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n", "data: {\"type\":\"open\"}\n\n"])
        let answer = try await IrohExchange.arriving(reading: { try await recv.read() }, stop: { await recv.stop() })
        XCTAssertEqual(answer.status, 200)
        var pieces = answer.body.makeAsyncIterator()
        let first = try await pieces.next()
        XCTAssertEqual(first, Data("data: {\"type\":\"open\"}\n\n".utf8), "the first event, while the stream goes on")
        let still = await recv.stopped
        XCTAssertFalse(still)
        let reading = Task { for try await _ in answer.body {} }
        try await Task.sleep(for: .milliseconds(50))
        reading.cancel()
        let stopped = await wait(until: recv)
        XCTAssertTrue(stopped, "the stream is stopped")

        let ended = Recv(["HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"])
        let whole = try await IrohExchange.arriving(reading: { try await ended.read() }, stop: { await ended.stop() }).whole()
        XCTAssertEqual(whole.body, Data("ok".utf8))
        let stoppedWhole = await ended.stopped
        XCTAssertFalse(stoppedWhole, "an answer read to its end is not stopped")
    }

    // (none of these binds an endpoint: nothing is asked of the network)

    func testOnlyARequestThatReadsIsSentTwice() {
        func asking(_ method: String?) -> URLRequest {
            var request = URLRequest(url: URL(string: "http://iroh/api/x")!)
            request.httpMethod = method
            return request
        }
        XCTAssertTrue(IrohExchange.repeatable(asking(nil)))
        XCTAssertTrue(IrohExchange.repeatable(asking("GET")))
        XCTAssertTrue(IrohExchange.repeatable(asking("head")))
        XCTAssertFalse(IrohExchange.repeatable(asking("POST")), "a note filed once, not twice")
        XCTAssertFalse(IrohExchange.repeatable(asking("PUT")))
    }

    /// A request that fails lets go only of the connection it failed on; one that failed
    /// waiting on a connection another request let go of asks again, unsent and uncounted.
    func testAFailureOnAConnectionAlreadyLetGoOfIsAskedAgain() {
        struct Broken: Error {}
        func next(sent: Bool, current: Bool, repeatable: Bool, counted: Int = 0, tries: Int = 1) -> IrohExchange.Next {
            IrohExchange.next(
                after: .init(epoch: 0, sent: sent, error: Broken()), current: current, repeatable: repeatable,
                counted: counted, tries: tries)
        }
        XCTAssertEqual(next(sent: false, current: false, repeatable: false), .again, "a write never sent may be sent")
        XCTAssertEqual(next(sent: false, current: false, repeatable: true, counted: 1, tries: 3), .again)
        XCTAssertEqual(next(sent: false, current: false, repeatable: true, counted: 1, tries: 4), .fail, "not for ever")
        XCTAssertEqual(next(sent: true, current: true, repeatable: true), .again, "a read asked once more")
        XCTAssertEqual(next(sent: true, current: true, repeatable: true, counted: 1, tries: 2), .fail)
        XCTAssertEqual(next(sent: true, current: false, repeatable: false), .fail, "a write that may have arrived")
        let timedOut = IrohExchange.Failed(epoch: 0, sent: false, error: IrohExchange.Unreachable(description: "late"))
        XCTAssertEqual(
            IrohExchange.next(after: timedOut, current: false, repeatable: true, counted: 0, tries: 1), .fail,
            "no second wait for a connection that did not come")

        final class FakeIrohError: IrohErrorProtocol, Error, @unchecked Sendable {
            let errKind: IrohErrorKind
            let text: String
            init(errKind: IrohErrorKind, text: String) {
                self.errKind = errKind
                self.text = text
            }
            func kind() -> IrohErrorKind { errKind }
            func isKind(kind: IrohErrorKind) -> Bool { errKind == kind }
            func message() -> String { text }
            func debugMessage() -> String { text }
        }
        XCTAssertNotNil(
            IrohExchange.oversized(FakeIrohError(errKind: .stream, text: "buffer too long"), limit: 64),
            "an oversized answer is a decode/limit error, not a dead connection")
        XCTAssertNil(IrohExchange.oversized(FakeIrohError(errKind: .stream, text: "reset by peer"), limit: 64))
        XCTAssertNil(IrohExchange.oversized(FakeIrohError(errKind: .connection, text: "too long"), limit: 64))
    }

    func testAServerIsNamedByItsTicketOrItsID() throws {
        let key = SecretKey.generate()
        let id = key.public().description
        XCTAssertEqual(try IrohServer(id).id, id)
        let ticket = try EndpointTicket.fromAddr(
            addr: EndpointAddr(
                id: key.public(), relayUrl: nil,
                addresses: ["127.0.0.1:4433"])
        ).description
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

    func testAServerIsReachedByWayOfTheRelayLastFound() throws {
        let key = SecretKey.generate()
        let id = key.public().description
        let home = "https://use1-1.relay.n0.iroh.link./"
        let moved = "https://euc1-1.relay.n0.iroh.link./"
        let bare = try IrohServer(id)
        XCTAssertNil(bare.relay)
        XCTAssertEqual(bare.via(nil), bare)
        let viaHome = bare.via(home)
        XCTAssertEqual(viaHome.id, id)
        XCTAssertEqual(viaHome.relay, home)
        XCTAssertEqual(viaHome.via(home), viaHome, "the relay it names already")
        // a ticket's direct addresses are kept when its relay changes
        let ticket = try IrohServer(
            EndpointTicket.fromAddr(addr: EndpointAddr(id: key.public(), relayUrl: home, addresses: ["127.0.0.1:4433"])).description)
        let viaMoved = ticket.via(moved)
        XCTAssertEqual(viaMoved.relay, moved)
        XCTAssertEqual(try viaMoved.address().directAddresses(), ["127.0.0.1:4433"])

        let suite = "moldable-iroh-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = RelayMemory(defaults: defaults)
        XCTAssertEqual(memory.reach(ticket), ticket, "nothing remembered: the ticket as it is")
        memory.remember(moved, for: id)
        XCTAssertEqual(memory.relay(for: id), moved)
        XCTAssertEqual(memory.reach(ticket).relay, moved, "the relay last found, over the ticket's")
        XCTAssertEqual(memory.reach(bare).relay, moved)
        XCTAssertNil(memory.relay(for: SecretKey.generate().public().description), "another server's is not this one's")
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

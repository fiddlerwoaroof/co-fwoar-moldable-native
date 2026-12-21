import XCTest
import os

@testable import MoldableCore

/// A server that answers a tree only when let (`release`), after a delay, differently
/// (`changed`), or never — and counts what it is asked.
final class Held: Transport, @unchecked Sendable {
    let inner: Transport
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var open = true
    var asked = 0
    var snapshots = 0
    /// What the server's trees say beyond the copy's: another title.
    var changed: String?
    var delay: Duration?
    init(_ inner: Transport) { self.inner = inner }

    /// From now on a tree is answered only when released.
    func hold() { lock.withLock { open = false } }
    func release() {
        let them = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            open = true
            defer { waiters = [] }
            return waiters
        }
        them.forEach { $0.resume() }
    }

    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func panes(name: String, state: JSON) async throws -> PaneTree {
        lock.withLock { asked += 1 }
        if let delay { try? await Task.sleep(for: delay) }
        let wait = lock.withLock { !open }
        if wait { await withCheckedContinuation { c in lock.withLock { waiters.append(c) } } }
        var tree = try await inner.panes(name: name, state: state)
        if let changed { tree.title = changed }
        return tree
    }
    func snapshot() async throws -> String {
        lock.withLock { snapshots += 1 }
        return try await inner.snapshot()
    }
    func library() async throws -> [String: String] { try await inner.library() }
}

/// Local first (facts#642deea1, facts#6191e5bc): a UI is drawn at once by the core from the
/// copy, the server asked meanwhile; its tree takes the place of the copy's only where it
/// differs; nothing waits on the server.
@MainActor
final class LocalFirstTests: XCTestCase {
    var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-first-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func copied() async throws -> (Session, Held, Flaky) {
        let inputs = try Fixtures.inputs
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let flaky = Flaky(
            LocalTransport(
                core: try Fixtures.core(), documents: docs,
                snapshot: try XCTUnwrap(inputs["snapshot"]).serialized,
                library: (inputs["library"]?.object ?? [:]).compactMapValues(\.string)))
        let server = Held(flaky)
        let session = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        await session.sync()
        XCTAssertTrue(session.hasGraph)
        return (session, server, flaky)
    }

    func testATapIsDrawnAtOnceFromTheCopyThoughTheServerNeverAnswers() async throws {
        let (s, server, _) = try await copied()
        await s.show("own", state: ["who": "grace"])
        await s.reconciling?.value
        let online = try XCTUnwrap(s.tree)

        server.hold()
        let start = ContinuousClock.now
        await s.show("own", state: ["who": "ada"])
        let waited = ContinuousClock.now - start
        XCTAssertEqual(s.state["who"], "ada", "drawn, the server not answering")
        XCTAssertFalse(s.loading)
        XCTAssertFalse(s.offline, "not offline: the server is still being asked")
        XCTAssertNotEqual(s.tree, online)
        XCTAssertLessThan(waited, s.patience, "nothing waited on the server")
        // and a gesture meanwhile is answered from the copy too
        await s.show("own", state: ["who": "grace"])
        XCTAssertEqual(s.tree?.root, online.root)
        server.release()
        await s.reconciling?.value
    }

    func testTheServersSameTreeDrawsNothingAgainAndAnotherTakesItsPlace() async throws {
        let (s, server, _) = try await copied()
        // (a server further away than the copy: the copy's drawing is the first)
        server.delay = .milliseconds(600)
        await s.show("own")
        await s.reconciling?.value
        guard case .document(let first) = s.displayed else { return XCTFail("nothing shown") }
        XCTAssertNotNil(first.graph, "drawn by the core from the copy")
        await s.redraw()
        guard case .document(let drawn) = s.displayed else { return XCTFail("nothing shown") }
        await s.reconciling?.value
        guard case .document(let after) = s.displayed else { return XCTFail("nothing shown") }
        XCTAssertEqual(after.drawing, drawn.drawing, "the server's tree was the same: nothing was drawn again")
        XCTAssertEqual(s.served?.name, "own")

        // the server's graph moved on: its tree takes the copy's place, and the copy is asked for again
        let before = server.snapshots
        server.changed = "Own, as the server has it now"
        await s.redraw()
        XCTAssertNotEqual(s.tree?.title, server.changed, "the copy's first")
        await s.reconciling?.value
        XCTAssertEqual(s.tree?.title, server.changed, "then the server's")
        XCTAssertFalse(s.offline)
        for _ in 0..<100 where server.snapshots == before { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(server.snapshots, before + 1, "the copy asked for again, behind what is shown")
        XCTAssertNil(s.notice, "and nothing said of it")
        await s.redraw()
        await s.reconciling?.value
        XCTAssertEqual(server.snapshots, before + 1, "once in a while at most")
    }

    func testWhatTheCopyCannotDrawWholeWaitsOnTheServerOnlyAWhile() async throws {
        let (s, server, _) = try await copied()
        var holds = false
        s.copyHolds = { _, _ in holds }
        s.patience = .milliseconds(150)
        // the server answering in time: its tree, and nothing of the copy's
        await s.show("own", state: ["who": "ada"])
        guard case .document(let online) = s.displayed else { return XCTFail("nothing shown") }
        XCTAssertNil(online.graph, "the server's")

        // the server not answering: the copy's drawing, after the patience, the server still asked
        server.hold()
        let start = ContinuousClock.now
        await s.show("own", state: ["who": "grace"])
        let waited = ContinuousClock.now - start
        XCTAssertGreaterThanOrEqual(waited, .milliseconds(150))
        XCTAssertLessThan(waited, .seconds(2))
        XCTAssertEqual(s.state["who"], "grace")
        guard case .document(let late) = s.displayed else { return XCTFail("nothing shown") }
        XCTAssertNotNil(late.graph, "the copy's")
        server.release()
        await s.reconciling?.value
        holds = true
    }

    func testTheServerFailingLeavesTheCopysDrawingSaidToBeOffline() async throws {
        let (s, _, flaky) = try await copied()
        flaky.down = true
        await s.show("own", state: ["who": "ada"])
        await s.reconciling?.value
        XCTAssertTrue(s.offline)
        XCTAssertTrue(s.notice?.hasPrefix("Offline") == true, s.notice ?? "nothing said")
        XCTAssertNotNil(s.retry)
        XCTAssertEqual(s.state["who"], "ada")
    }

    func testWhatIsFetchedAheadIsWhatTheDeviceNeedsToDrawIt() async throws {
        let (s, server, _) = try await copied()
        server.delay = .milliseconds(600)
        var given: [[String]] = []
        s.ahead.conditions = { .open }
        s.ahead.candidates = { _, _ in ["browse", "own", "graph"].map { AheadCandidate(name: $0, why: "test") } }
        s.ahead.prefetch = { _, chunk, allowance in
            XCTAssertGreaterThan(allowance, 0)
            given.append(chunk.map(\.name))
            return 10
        }
        await s.show("own")
        await s.reconciling?.value
        for _ in 0..<100 where given.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(given, [["browse", "graph"]], "in one request, never the tree shown")
        let asked = server.asked
        await s.show("browse")
        XCTAssertEqual(s.ahead.stats.hits, 1, "readied ahead: a hit")
        XCTAssertEqual(s.ahead.stats.fetched, 2)
        XCTAssertEqual(s.ahead.stats.bytes, 10)
        await s.reconciling?.value
        XCTAssertEqual(server.asked, asked + 1, "no tree was fetched ahead; the one gone to was asked for, behind it")
        XCTAssertEqual(s.ahead.stats.drawnFirst, 2)
    }
}

/// What a carrier that gets no answer throws.
struct Lost: Error {}

/// What is learnt of the server from the requests made anyway (facts#6191e5bc).
final class ReachabilityTests: XCTestCase {
    final class Carrier: HTTPExchange, @unchecked Sendable {
        var fails = true
        var sent = 0
        func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
            sent += 1
            if fails { throw Lost() }
            return (404, Data())
        }
    }

    final class Clock: @unchecked Sendable {
        var now = ContinuousClock.now
    }

    func testAFailureRefusesReadsAtOnceForAWhileThatDoublesAndAnAnswerClearsIt() async throws {
        let carrier = Carrier()
        let clock = Clock()
        let reach = Reachability(watching: false, clock: { clock.now })
        let exchange = BackoffExchange(inner: carrier, reachability: reach)
        let get = URLRequest(url: URL(string: "http://wiki.invalid/api/ui")!)
        var post = get
        post.httpMethod = "POST"

        await assertThrowsAsync(try await exchange.send(get)) { XCTAssertTrue($0 is Lost) }
        XCTAssertFalse(reach.reachable)
        await assertThrowsAsync(try await exchange.send(get)) { XCTAssertTrue($0 is Reachability.Waiting) }
        XCTAssertEqual(carrier.sent, 1, "refused at once: not sent")
        await assertThrowsAsync(try await exchange.send(post)) { XCTAssertTrue($0 is Lost) }
        XCTAssertEqual(carrier.sent, 2, "a write is the person's act: always sent")
        var asked = post
        asked.url = URL(string: "http://wiki.invalid/api/ui-panes")
        await assertThrowsAsync(try await exchange.send(asked)) { XCTAssertTrue($0 is Reachability.Waiting, "a read asked by POST") }
        XCTAssertEqual(carrier.sent, 2)

        // the write failed too: two failures in a row, two seconds; a third, four
        clock.now += .milliseconds(1100)
        XCTAssertFalse(reach.reachable, "the while has doubled")
        clock.now += .seconds(1)
        XCTAssertTrue(reach.reachable)
        await assertThrowsAsync(try await exchange.send(get)) { XCTAssertTrue($0 is Lost) }
        clock.now += .milliseconds(3900)
        XCTAssertFalse(reach.reachable)
        clock.now += .milliseconds(200)
        XCTAssertTrue(reach.reachable)

        // an answer, whatever its status, clears it
        carrier.fails = false
        let (status, _) = try await exchange.send(get)
        XCTAssertEqual(status, 404)
        carrier.fails = true
        await assertThrowsAsync(try await exchange.send(get)) { _ in }
        clock.now += .milliseconds(1100)
        XCTAssertTrue(reach.reachable, "back to the first while")

        // and it is never more than the longest
        for _ in 0..<20 { reach.failed() }
        clock.now += Reachability.longest
        XCTAssertTrue(reach.reachable)
        reach.failed()
        reach.reset()
        XCTAssertTrue(reach.reachable, "forgotten when the network changes")
    }

    func testCancellingOrAMalformedAnswerIsNotTheServerOutOfReach() {
        XCTAssertFalse(Reachability.unanswered(CancellationError()))
        XCTAssertFalse(Reachability.unanswered(URLError(.cancelled)))
        XCTAssertFalse(Reachability.unanswered(HTTP1.Malformed(description: "cut short")))
        XCTAssertTrue(Reachability.unanswered(URLError(.timedOut)))
        XCTAssertEqual(
            plainly(Reachability.Waiting(seconds: 4)), "The server didn't answer a moment ago; this device will try it again in 4 s.")
    }
}

func assertThrowsAsync<T>(
    _ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line,
    _ handler: (Error) -> Void
) async {
    do {
        _ = try await expression()
        XCTFail("did not throw", file: file, line: line)
    } catch {
        handler(error)
    }
}

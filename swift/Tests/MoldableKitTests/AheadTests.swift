import XCTest

@testable import MoldableCore

/// A transport that keeps which trees were asked of it, in order.
final class Counted: Transport, @unchecked Sendable {
    let inner: Transport
    private let lock = NSLock()
    private var names: [String] = []
    var asked: [String] { lock.withLock { names } }
    init(_ inner: Transport) { self.inner = inner }
    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func panes(name: String, state: JSON) async throws -> PaneTree {
        lock.withLock { names.append(name) }
        return try await inner.panes(name: name, state: state)
    }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }
}

/// Fetching ahead: what the shown tree reaches is asked for after it is drawn, in the
/// application's order, within the network's allowance; a navigation takes its tree if
/// it is there and drops the rest.
@MainActor
final class AheadTests: XCTestCase {
    func server() throws -> (Counted, [String]) {
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        return (Counted(LocalTransport(core: try Fixtures.core(), documents: docs)), docs.keys.sorted())
    }

    func session(_ server: Counted, reaching: [String]) throws -> Session {
        let session = Session(transport: server, core: try Fixtures.core())
        session.ahead.conditions = { .open }
        session.ahead.candidates = { _, _ in reaching.map { AheadCandidate(name: $0, why: "test") } }
        return session
    }

    /// Until `done`, or a second has passed.
    func wait(_ done: @escaping @MainActor () -> Bool) async {
        var tries = 0
        while !done(), tries < 200 {
            try? await Task.sleep(for: .milliseconds(5))
            tries += 1
        }
    }

    func testWhatATreeReachesIsFetchedAndShownAtOnceWhenGoneTo() async throws {
        let (server, names) = try server()
        let (a, b) = (names[0], names[1])
        let session = try session(server, reaching: [a, b])
        await session.show(a)
        await wait { session.ahead.stats.fetched == 1 }
        // the tree shown is not fetched again ahead of itself
        XCTAssertEqual(server.asked, [a, b])
        XCTAssertEqual(session.ahead.stats.navigations, 1)
        XCTAssertEqual(session.ahead.stats.hits, 0)
        XCTAssertGreaterThan(session.ahead.stats.bytes, 0)

        await session.show(b)
        XCTAssertEqual(session.ahead.stats.hits, 1)
        XCTAssertEqual(session.ahead.stats.hitRate, 0.5)
        XCTAssertEqual(session.name, b)
        XCTAssertFalse(session.loading)
        // the server was still asked for it (its answer the same: nothing drawn again)
        await session.reconciling?.value
        XCTAssertEqual(Array(server.asked.prefix(3)), [a, b, b])
    }

    func testANavigationDropsWhatWasFetchedForTheTreeLeft() async throws {
        let (server, names) = try server()
        let (a, b, c) = (names[0], names[1], names[2])
        let session = try session(server, reaching: [b])
        await session.show(a)
        await wait { session.ahead.stats.fetched == 1 }
        session.ahead.candidates = { _, _ in [] }
        await session.show(c)
        await session.show(b)
        XCTAssertEqual(session.ahead.stats.navigations, 3)
        XCTAssertEqual(session.ahead.stats.hits, 0, "b was fetched for a, and a was left for c")
    }

    func testNothingIsFetchedInLowDataModeAndNoMoreThanTheBudget() async throws {
        let (server, names) = try server()
        let session = try session(server, reaching: Array(names[1...3]))
        session.ahead.conditions = { .closed }
        await session.show(names[0])
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(server.asked, [names[0]])

        // one at a time, and a budget the first tree spends
        session.ahead.conditions = { .open }
        session.ahead.width = 1
        session.ahead.budget = 1
        await session.show(names[4])
        await wait { session.ahead.stats.fetched == 1 }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(session.ahead.stats.fetched, 1)
        XCTAssertEqual(server.asked, [names[0], names[4], names[1]])

        // a relayed or expensive network: a quarter
        session.ahead.budget = 400
        session.ahead.conditions = { .narrow }
        XCTAssertEqual(session.ahead.allowance, 100)
    }

    func testALinkRestedOnIsFetchedNowAndNoApplicationHookFetchesNothing() async throws {
        let (server, names) = try server()
        let session = try session(server, reaching: [])
        await session.show(names[0])
        session.ahead.anticipate(AheadCandidate(name: names[1], why: "held"), in: session)
        session.ahead.anticipate(AheadCandidate(name: names[1], why: "held"), in: session)
        await wait { session.ahead.stats.fetched == 1 }
        XCTAssertEqual(server.asked, [names[0], names[1]], "asked for once, though rested on twice")
        await session.show(names[1])
        XCTAssertEqual(session.ahead.stats.hits, 1)

        let plain = Session(transport: server, core: try Fixtures.core())
        await plain.show(names[0])
        plain.ahead.anticipate(AheadCandidate(name: names[2]), in: plain)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(plain.ahead.stats, Ahead.Stats())
    }

    func testTheSameDrawingIsToldWhateverCameWithIt() throws {
        var one = PaneTree(["title": "T", "root": ["tag": "column"], "texts": ["a": "x"]])
        let other = PaneTree(["title": "T", "root": ["tag": "column"]])
        XCTAssertTrue(one.sameDrawing(as: other))
        XCTAssertNotEqual(one, other)
        one.root = ["tag": "row"]
        XCTAssertFalse(one.sameDrawing(as: other))
    }
}

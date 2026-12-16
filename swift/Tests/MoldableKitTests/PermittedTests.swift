import XCTest

@testable import MoldableCore

/// A server whose session may do `ops`: every table it draws says so.
private final class Permitting: Transport, @unchecked Sendable {
    let inner: Transport
    var ops: JSON = ["read"]
    var drawn: [String] = []
    var isAway = false

    init(_ inner: Transport) { self.inner = inner }

    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func panes(name: String, state: JSON) async throws -> PaneTree {
        drawn.append(name)
        var tree = try await inner.panes(name: name, state: state)
        var table = tree.table.object ?? [:]
        table["ops"] = ops
        tree.table = .object(table)
        return tree
    }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }
    func read(_ path: String, _ query: [URLQueryItem]) async throws -> JSON {
        guard !isAway, path == "/api/session" else { throw URLError(.notConnectedToInternet) }
        return ["ops": ops]
    }
}

/// What a connection may do, changed at the server while the app is open.
@MainActor
final class PermittedTests: XCTestCase {
    func testWhatTheConnectionIsGivenMeanwhileIsTakenUp() async throws {
        let own = try XCTUnwrap(Fixtures.documents().first { $0.name == "own" })
        let server = Permitting(
            LocalTransport(core: try Fixtures.core(), documents: ["own": (title: "own", source: own.source)]))
        let session = Session(transport: server, core: try Fixtures.core())
        await session.renewOperations()
        XCTAssertEqual(server.drawn, [], "nothing is shown yet")
        await session.show("own")
        await session.settled()
        XCTAssertFalse(session.enabled("design-shown"))
        XCTAssertEqual(
            session.withheld("design-shown"), "Not allowed here: it needs “design”, which this connection was not given.")
        XCTAssertNil(session.withheld("show-home"))
        await session.run(["design-shown"])
        XCTAssertNil(session.molding)
        XCTAssertEqual(session.notice, session.withheld("design-shown"), "run all the same: it says why not")

        server.drawn = []
        await session.renewOperations()
        XCTAssertEqual(server.drawn, [], "the same as it was: nothing is drawn again")
        server.ops = ["design", "read"]
        server.isAway = true
        await session.renewOperations()
        XCTAssertFalse(session.enabled("design-shown"), "a server that does not answer changes nothing")
        server.isAway = false
        await session.renewOperations()
        await session.settled()
        XCTAssertEqual(server.drawn, ["own"])
        XCTAssertTrue(session.enabled("design-shown"))
        XCTAssertNil(session.withheld("design-shown"))
    }
}

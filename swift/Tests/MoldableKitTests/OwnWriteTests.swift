import XCTest

@testable import MoldableCore

/// A server that writes: what it was asked to write is kept (`written`), and answered with
/// nothing to say; the rest is `Held`'s.
final class Writes: Transport, @unchecked Sendable {
    let inner: Held
    private let lock = NSLock()
    private var kept: [(path: String, headers: [String: String])] = []
    var written: [(path: String, headers: [String: String])] { lock.withLock { kept } }
    init(_ inner: Held) { self.inner = inner }

    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func panes(name: String, state: JSON) async throws -> PaneTree { try await inner.panes(name: name, state: state) }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }
    func write(_ path: String, _ body: JSON) async throws -> JSON { try await write(path, body, headers: [:]) }
    func write(_ path: String, _ body: JSON, headers: [String: String]) async throws -> JSON {
        lock.withLock { kept.append((path, headers)) }
        return [:]
    }
}

@MainActor
final class Followed {
    var times = 0
}

/// What the reader wrote themself is drawn again whole, the drawing its rebuild brings
/// included; a change from another session, an agent or a file edited on disk is only
/// noted (facts#fb0046ce, facts#8d71877c). Which is which is the core's to say.
@MainActor
final class OwnWriteTests: XCTestCase {
    func session() throws -> (Session, Held, Writes) {
        let inputs = try Fixtures.inputs
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let server = Held(
            LocalTransport(
                core: try Fixtures.core(), documents: docs,
                snapshot: try XCTUnwrap(inputs["snapshot"]).serialized,
                library: (inputs["library"]?.object ?? [:]).compactMapValues(\.string)))
        let writes = Writes(server)
        return (Session(transport: writes, core: Core()), server, writes)
    }

    func testTheSessionsOwnChangeIsDrawnWhenItsRebuildEndsWhileAnothersIsNoted() async throws {
        let (s, server, writes) = try session()
        let followed = Followed()
        s.onWrite = { _ in followed.times += 1 }
        await s.show("own")
        XCTAssertNotNil(s.tree)

        // a change from elsewhere: a rebuild ends that nothing of this session's began
        server.changed = "Own, as another session left it"
        await s.rebuildEnded(rebuilt: true)
        XCTAssertNotNil(s.changed, "another's change is noted")
        XCTAssertNotEqual(s.tree?.title, server.changed, "and not drawn")
        await s.run(["reload"])
        XCTAssertEqual(s.tree?.title, server.changed)
        XCTAssertNil(s.changed)

        // the session's own change: written, the application told (it follows the rebuild),
        // and what is shown drawn again by the server
        server.changed = "Own, as the change left it"
        let ran = await s.perform(["change", "own-object", ["value": "status"], ["value": "open"], ["value": "done"]])
        XCTAssertTrue(ran)
        XCTAssertEqual(writes.written.map(\.path), ["/api/change"])
        XCTAssertEqual(writes.written.first?.headers["Moldable-Scope"], "own-object")
        XCTAssertEqual(followed.times, 1)
        XCTAssertEqual(s.tree?.title, server.changed, "drawn again over what was written")
        XCTAssertNil(s.changed)

        // … and the drawing its rebuild brings is drawn, not noted
        server.changed = "Own, rebuilt after the change"
        await s.rebuildEnded(rebuilt: true)
        XCTAssertNil(s.changed, "the session's own doing: nothing said")
        XCTAssertEqual(s.tree?.title, server.changed, "drawn as it now is")

        // the write is let go of with that rebuild: what comes after is another's
        server.changed = "Own, changed elsewhere since"
        await s.rebuildEnded(rebuilt: true)
        XCTAssertNotNil(s.changed, "noted again")
        XCTAssertNotEqual(s.tree?.title, server.changed)
    }

    func testAWriteIsHeldByWhatWasShownAndLetGoOfWhenARebuildEnds() async throws {
        let (s, server, _) = try session()
        await s.show("own", state: ["who": "ada"])
        await s.wroteShown()
        // another screen shown when the rebuild ends: not the write's, and it is let go of
        await s.show("own", state: ["who": "grace"])
        server.changed = "Own, rebuilt"
        await s.rebuildEnded(rebuilt: true)
        XCTAssertNotNil(s.changed, "what the write was not made on is noted")
        XCTAssertEqual(s.written, [])

        // a rebuild that ended before it was followed still lets the write go
        await s.run(["reload"])
        await s.wroteShown()
        XCTAssertNotEqual(s.written, [])
        await s.rebuildEnded(rebuilt: false)
        XCTAssertEqual(s.written, [])
        XCTAssertNil(s.changed)
    }
}

import XCTest

@testable import MoldableCore

/// A transport that can be taken down, as a server out of reach is.
final class Flaky: Transport, @unchecked Sendable {
    struct Down: Error, CustomStringConvertible { var description: String { "the server is down" } }
    let inner: Transport
    var down = false
    init(_ inner: Transport) { self.inner = inner }
    func check() throws { if down { throw Down() } }
    func listing() async throws -> [UIEntry] { try check(); return try await inner.listing() }
    func panes(name: String, state: JSON) async throws -> PaneTree { try check(); return try await inner.panes(name: name, state: state) }
    func snapshot() async throws -> String { try check(); return try await inner.snapshot() }
    func library() async throws -> [String: String] { try check(); return try await inner.library() }
}

/// A transport that says when a tree is asked of it, while the answer is still awaited.
final class Watched: Transport, @unchecked Sendable {
    let inner: Transport
    var asked: (@MainActor () -> Void)?
    init(_ inner: Transport) { self.inner = inner }
    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func panes(name: String, state: JSON) async throws -> PaneTree {
        if let asked { await MainActor.run { asked() } }
        return try await inner.panes(name: name, state: state)
    }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }
}

/// Phase 3: reading without the server. The "server" here is the core over the
/// fixtures (LocalTransport); the session under test keeps its own copy and its own
/// core, which starts with no graph at all.
@MainActor
final class OfflineTests: XCTestCase {
    var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-offline-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func server() throws -> Flaky {
        let inputs = try Fixtures.inputs
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        return Flaky(
            LocalTransport(
                core: try Fixtures.core(), documents: docs,
                snapshot: try XCTUnwrap(inputs["snapshot"]).serialized,
                library: (inputs["library"]?.object ?? [:]).compactMapValues(\.string)))
    }

    func testAnotherScreenOnItsWayIsToldFromTheSameOneDrawnAgain() async throws {
        let server = Watched(try server())
        let session = Session(transport: server, core: try Core(), cache: OfflineCache(directory: dir))
        var seen: [[Bool]] = []
        server.asked = { seen.append([session.loading, session.arriving]) }

        await session.show("own", state: ["who": "grace"])
        XCTAssertEqual(seen, [[true, true]], "another screen is arriving: what is shown is veiled at once")
        XCTAssertFalse(session.loading)
        XCTAssertFalse(session.arriving)

        await session.redraw()
        XCTAssertEqual(seen.last, [true, false], "the same screen drawn again is not another arriving")
        XCTAssertFalse(session.arriving)
    }

    func testALaunchBeginsFromTheFrameKept() async throws {
        let server = Watched(try server())
        let cache = OfflineCache(directory: dir)
        // the first launch: nothing kept, the frame is the server's, and is kept
        let first = Session(transport: server, core: try Core(), cache: cache)
        let loaded = await first.loadFrame("own")
        XCTAssertTrue(loaded)
        let drawn = try XCTUnwrap(first.frameTree)
        XCTAssertEqual(cache.frame("own")?.tree, drawn, "kept as it was drawn")

        // the next: the frame is there before the server is asked for it
        let second = Session(transport: server, core: try Core(), cache: cache)
        var hadFrameWhenAsked: [Bool] = []
        server.asked = { hadFrameWhenAsked.append(second.frameTree != nil) }
        let again = await second.loadFrame("own")
        XCTAssertTrue(again)
        XCTAssertEqual(second.frameTree, drawn)
        XCTAssertEqual(second.frame, drawn.source)
        for _ in 0..<100 where hadFrameWhenAsked.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(hadFrameWhenAsked, [true], "the server is still asked, behind what is shown")

        // and with the server out of reach it stands, with nothing said
        let down = Flaky(server)
        down.down = true
        let third = Session(transport: down, core: try Core(), cache: cache)
        let offline = await third.loadFrame("own")
        XCTAssertTrue(offline)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(third.frameTree, drawn)
        XCTAssertNil(third.notice)
    }

    func testAUIIsReadFromTheCopyWhenTheServerIsOutOfReach() async throws {
        let server = try server()
        let session = Session(transport: server, core: try Core(), cache: OfflineCache(directory: dir))
        XCTAssertFalse(session.hasGraph, "nothing kept yet")
        let kept = await session.sync()
        XCTAssertEqual(kept, session.uis.count)
        XCTAssertGreaterThan(kept, 5)
        XCTAssertTrue(session.hasGraph)

        await session.show("own", state: ["who": "grace"])
        let online = try XCTUnwrap(session.tree)
        XCTAssertFalse(session.offline)

        server.down = true
        await session.show("own", state: ["who": "grace"])
        XCTAssertTrue(session.offline)
        XCTAssertEqual(session.tree, online, "the copy draws what the server drew")
        XCTAssertTrue(session.notice?.hasPrefix("Offline") == true)
        XCTAssertTrue(session.notice?.hasSuffix("The server is down.") == true, "and why: \(session.notice ?? "")")

        // and the loop goes on offline: a tap, a new state, the tree made again from the copy
        let ada: JSON = ["eid": 3, "type": "person", "title": "Ada Lovelace", "object": "ada", "ns": "person"]
        await session.gesture("select", on: ada)
        XCTAssertEqual(session.state["who"], "ada")
        XCTAssertTrue(session.offline)
        let region = session.tree?.root?.children.first { $0.tag == "region" }
        XCTAssertEqual(region?.children.first { $0.tag == "inspector" }?["inspecting"]?["ref"], "ada")
    }

    func testANewSessionReadsTheCopyKeptBefore() async throws {
        let server = try server()
        _ = await Session(transport: server, core: try Core(), cache: OfflineCache(directory: dir)).sync()
        server.down = true
        let later = Session(transport: server, core: try Core(), cache: OfflineCache(directory: dir))
        XCTAssertTrue(later.hasGraph)
        await later.refreshListing()
        XCTAssertTrue(later.offline)
        XCTAssertTrue(later.uis.contains { $0.name == "browse" })
        await later.show("browse")
        XCTAssertEqual(later.tree?.title, "Browse")
        XCTAssertNotNil(later.tree?.root)
    }

    func testTestedTranslatorsAreAnsweredOnTheDevice() async throws {
        let server = try server()
        let session = Session(transport: server, core: try Core(), cache: OfflineCache(directory: dir))
        let ada: JSON = ["eid": 3, "type": "person", "title": "Ada Lovelace", "object": "ada", "ns": "person"]
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]

        await session.show("own")
        XCTAssertNotEqual(
            session.pointerDoc("describe", on: ada), "Show whom they know",
            "with no copy of the graph, a tested translator does not apply")

        await session.sync()
        await session.show("own")
        XCTAssertEqual(session.tested, ["1": ["ada": true]], "only ada knows someone")
        XCTAssertEqual(session.pointerDoc("describe", on: ada), "Show whom they know")
        XCTAssertNotEqual(session.pointerDoc("describe", on: grace), "Show whom they know")

        server.down = true
        await session.show("own")
        XCTAssertTrue(session.offline)
        XCTAssertEqual(session.tested, ["1": ["ada": true]])
        session.point(at: "sec")
        session.heading("sec", isAt: 0)
        XCTAssertEqual(session.fragment, "sec")
        XCTAssertEqual(session.reading, "sec")

        // Presenting a custom screen atomically replaces per-screen state.
        final class CustomBox {}
        weak var weakBox: CustomBox?
        do {
            let box = CustomBox()
            weakBox = box
            session.present(PaneTree(["title": "Custom", "root": ["tag": "made", "kind": "control"]]), model: box)
            XCTAssertNil(session.name)
            XCTAssertEqual(session.state, [:])
            XCTAssertTrue(session.offline, "custom screens preserve offline status while server is unreachable")
            XCTAssertEqual(session.tested, [:], "custom screens do not inherit stale tested translators")
            XCTAssertNil(session.fragment)
            XCTAssertNil(session.reading)
            XCTAssertTrue(session.customModel(as: CustomBox.self) === box)
        }
        server.down = false
        await session.show("own")
        XCTAssertFalse(session.offline)
        XCTAssertNil(session.customModel(as: CustomBox.self))
        XCTAssertNil(weakBox, "custom screen model is released when another screen replaces it")
    }

    func testTheCacheKeepsWhatItIsGiven() throws {
        let cache = OfflineCache(directory: dir)
        XCTAssertNil(cache.snapshot)
        try cache.saveSource("a/b", "{:ui/title \"x\"}")
        XCTAssertEqual(cache.source("a/b"), "{:ui/title \"x\"}")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("documents/a").path),
            "a name is a file name, never a path")
        let entries = [UIEntry(name: "n", title: "T", doc: "d"), UIEntry(name: "p", title: "Page", doc: "", isInternal: true)]
        try cache.saveListing(entries)
        XCTAssertEqual(cache.listing, entries)
        try cache.clear()
        XCTAssertNil(cache.listing)
        XCTAssertEqual(OfflineCache.forServer(URL(string: "http://127.0.0.1:8799")!).directory.lastPathComponent, "127.0.0.1_8799_")
    }
}

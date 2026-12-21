import XCTest
import os

@testable import MoldableCore

/// The graph's core apart from the one that answers what a hand does (ticket:00cd00a0): a
/// tap waits for no drawing, a newer copy is taken up beside the one in use, a drawing is
/// of one graph, and nothing is loaded that nobody reads.
@MainActor
final class GraphCoreTests: XCTestCase {
    /// A server whose graph is copied anew, or is as it was (`version`).
    final class Moving: Transport, @unchecked Sendable {
        let inner: Flaky
        var graph: String
        var version: String? = "1"
        init(_ inner: Flaky, graph: String) { (self.inner, self.graph) = (inner, graph) }
        func listing() async throws -> [UIEntry] { try await inner.listing() }
        func panes(name: String, state: JSON) async throws -> PaneTree { try await inner.panes(name: name, state: state) }
        func snapshot() async throws -> String { graph }
        func snapshot(holding held: String?) async throws -> (text: String?, version: String?) {
            try inner.check()
            return (version != nil && held == version ? nil : graph, version)
        }
        func library() async throws -> [String: String] { try await inner.library() }
    }

    /// Counts the cores started, and holds one back as it starts.
    final class Starts: Sendable {
        /// The threads they were started on, in order, and what holds the next.
        private let state = OSAllocatedUnfairLock(uncheckedState: (threads: [String](), held: DispatchSemaphore?.none))
        var count: Int { threads.count }
        var threads: [String] { state.withLock { $0.threads } }
        /// The next core started waits until `gate` is signalled.
        func hold(next gate: DispatchSemaphore) { state.withLock { $0.held = gate } }

        func core() -> Core {
            Core(script: { [self] in
                let name = Thread.current.name ?? ""
                let gate = state.withLock { s -> DispatchSemaphore? in
                    defer { s.held = nil }
                    s.threads.append(name)
                    return s.held
                }
                gate?.wait()
                return try Core.bundledScript()
            })
        }
    }

    private var dir: URL!
    private let starts = Starts()

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-graph-\(UUID().uuidString)")
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func session() throws -> (Session, Moving) {
        let inputs = try Fixtures.inputs
        let graph = try XCTUnwrap(inputs["snapshot"]).serialized
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let server = Moving(
            Flaky(
                LocalTransport(
                    core: try Fixtures.core(), documents: docs, snapshot: graph,
                    library: (inputs["library"]?.object ?? [:]).compactMapValues(\.string))), graph: graph)
        return (Session(transport: server, core: starts.core(), cache: OfflineCache(directory: dir)), server)
    }

    /// The same, its copy kept and in use and the server out of reach, `own` shown from it.
    private func offline() async throws -> (Session, Moving) {
        let (s, server) = try session()
        await s.sync()
        server.inner.down = true
        await s.show("own", state: ["who": "grace"])
        XCTAssertTrue(s.offline)
        await s.settled()
        return (s, server)
    }

    /// The graph as it is after a change to it: somebody is called something else.
    private func change(_ server: Moving) {
        server.graph = server.graph.replacingOccurrences(of: "Ada Lovelace", with: "Ada Byron")
        server.version = "2"
    }

    /// A core kept busy, as by a long drawing, until what is returned is called.
    private func busy(_ room: CoreRoom) async -> () -> Void {
        let go = DispatchSemaphore(value: 0)
        let (begun, begin) = AsyncStream.makeStream(of: Void.self)
        Task.detached {
            _ = try? await room.ask { _ in
                begin.finish()
                go.wait()
            }
        }
        for await _ in begun {}
        return { go.signal() }
    }

    private func until(_ what: String, _ holds: () -> Bool) async throws {
        for _ in 0..<1000 where !holds() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(holds(), what)
    }

    private func says(_ s: Session, _ text: String) -> Bool { s.tree?.json.serialized.contains(text) == true }

    func testATapIsAnsweredWhileALongDrawingRuns() async throws {
        let (s, _) = try await offline()
        let go = await busy(s.graph)
        let drawing = Task { await s.redraw() }
        try await until("the drawing waits") { s.loading }

        // a menu, what a gadget may do, a palette, an address: none waits for the drawing
        let ada: JSON = ["eid": 3, "type": "person", "title": "Ada Lovelace", "object": "ada", "ns": "person"]
        let answer = await s.answered(for: ada)
        XCTAssertEqual(answer.hit("select")?["command"]?.array?.first?.string, "pick")
        XCTAssertFalse(answer.menu.isEmpty)
        // a tap is taken: the command run, its state held, though the tree is still to come
        let tap = Task { await s.gesture("select", on: ada) }
        try await until("the tap is answered") { s.state["who"] == "ada" }
        // one that only asks (a question before it runs) is whole
        await s.run(["forget"])
        XCTAssertNotNil(s.confirming)
        XCTAssertTrue(s.loading, "and the drawing is not done yet")

        go()
        await drawing.value
        await tap.value
        XCTAssertFalse(s.loading)
        let region = s.tree?.root?.children.first { $0.tag == "region" }
        XCTAssertEqual(region?.children.first { $0.tag == "inspector" }?["inspecting"]?["ref"], "ada")
    }

    func testANewCopyTakesItsPlaceWhileADrawingRunsAndIsNotMixedWithIt() async throws {
        let (s, server) = try await offline()
        let old = s.graph
        server.inner.down = false
        change(server)
        // a drawing begun on the copy in use (the server answers nothing it is asked to draw)
        let go = await busy(old)
        server.inner.down = true
        let drawing = Task { await s.redraw() }
        try await until("the drawing waits") { s.loading }
        await letGo()
        server.inner.down = false
        let copied = Task { await s.sync() }
        // the new graph is in place though the old one's core is still drawing
        try await until("the new copy is in use") { s.graph != old }
        _ = await copied.value
        XCTAssertTrue(s.loading)
        server.inner.down = true

        go()
        await drawing.value
        await s.answering?.value
        XCTAssertTrue(says(s, "Ada Lovelace"), "the drawing is of the graph it was begun on")
        XCTAssertFalse(says(s, "Ada Byron"))
        XCTAssertEqual(s.drawnUI?.graph, old, "and what is asked of it since is asked of that one")

        await s.redraw()
        XCTAssertTrue(says(s, "Ada Byron"), "the next is of the new one")
        XCTAssertFalse(says(s, "Ada Lovelace"))
        XCTAssertEqual(s.drawnUI?.graph, s.graph)
    }

    func testNothingWaitsWhileANewCopyIsLoaded() async throws {
        let (s, server) = try await offline()
        XCTAssertEqual(starts.count, 2)
        server.inner.down = false
        change(server)
        let gate = DispatchSemaphore(value: 0)
        starts.hold(next: gate)
        let copied = Task { await s.sync() }
        try await until("the new copy is being loaded") { starts.count == 3 }
        server.inner.down = true
        await s.show("own", state: ["who": "ada"])
        XCTAssertTrue(s.offline)
        XCTAssertTrue(says(s, "Ada Lovelace"), "the copy in use still draws")
        gate.signal()
        _ = await copied.value
        await s.redraw()
        XCTAssertTrue(says(s, "Ada Byron"))
    }

    /// Where the session does not draw from its copy first (`drawsFirst` off), online the
    /// server draws and the graph is loaded only when something reads it.
    func testTheGraphIsLoadedOnlyWhenSomethingReadsIt() async throws {
        let (s, server) = try session()
        s.drawsFirst = false
        await s.sync()
        XCTAssertTrue(s.hasGraph)
        await s.show("own")
        await s.settled()
        XCTAssertEqual(starts.threads, ["co.fwoar.moldable.core"], "online the server draws: one core, and it has no graph")
        server.inner.down = true
        await s.show("own")
        XCTAssertTrue(s.offline)
        XCTAssertEqual(starts.threads, ["co.fwoar.moldable.core", "co.fwoar.moldable.graph"])
        // copied again with nothing changed: what is loaded stays
        server.inner.down = false
        let graph = s.graph
        await s.sync()
        XCTAssertEqual(s.graph, graph)
        XCTAssertEqual(starts.count, 2)
        // and with a change, another
        change(server)
        await s.sync()
        XCTAssertNotEqual(s.graph, graph)
        XCTAssertEqual(starts.count, 3)
    }

    func testACopyThatCannotBeReadIsSaidAndTheOneInUseStays() async throws {
        let (s, server) = try await offline()
        let graph = s.graph
        server.inner.down = false
        (server.graph, server.version) = ("{not a graph", "2")
        await s.sync()
        XCTAssertTrue(s.notice?.hasPrefix("The offline copy couldn't be read.") == true, s.notice ?? "nothing said")
        XCTAssertEqual(s.graph, graph)
        server.inner.down = true
        await s.show("own")
        XCTAssertTrue(says(s, "Ada Lovelace"))

        // with none in use, it is said when it is first read, and there is no copy
        let later = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        await later.show("own")
        XCTAssertNil(later.tree)
        XCTAssertFalse(later.hasGraph)
    }

    /// The core of a build older than its code says so, whichever thread it is on.
    func testACoreOlderThanTheCodeSaysSoWhenItDraws() async throws {
        let (first, server) = try session()
        await first.sync()
        server.inner.down = true
        let script = try Core.bundledScript()
        let s = Session(
            transport: server, core: Core(script: { script + "\n;delete globalThis.moldableCore.panesJSON;" }),
            cache: OfflineCache(directory: dir))
        await s.show("own")
        XCTAssertTrue(s.notice?.contains("a core older than its code") == true, s.notice ?? "nothing said")
    }

    func testBothCoresAreAnsweredByOneHost() async throws {
        let room = CoreRoom(Core(script: { "var moldableCore = {offered: (name) => moldableHost[name]()}" }, host: ["a": { _ in "one" }]))
        let other = room.another(name: "other")
        room.provide("b") { _ in "two" }
        let third = room.another(name: "third")
        for core in [room, other, third] {
            let said = try await core.ask { [try $0.offered("a", []), try $0.offered("b", [])] }
            XCTAssertEqual(said, ["one", "two"])
        }
        other.provide("a") { _ in "three" }
        let said = try await room.ask { try $0.offered("a", []) }
        XCTAssertEqual(said, "three")
    }

    private func letGo() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
    }
}

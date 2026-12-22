import XCTest

@testable import MoldableCore

/// The copy's graph brought to the server's by difference (ticket:6a22da5d): by the fast
/// path, by a walk down the server's tree, and taken whole from a server that speaks none
/// of it. The server's answers are its own (Fixtures/sync.json, made by
/// co.fwoar.moldable-native.sync-test/recorded): a copy and what brings it to another.
@MainActor
final class SyncTests: XCTestCase {
    /// A server answering a copy from the fixture: by the difference, or by a walk.
    final class Syncing: Transport, @unchecked Sendable {
        let fixture: JSON
        let walks: Bool
        let speaks: Bool
        var asked: [String] = []
        init(_ fixture: JSON, walks: Bool = false, speaks: Bool = true) {
            (self.fixture, self.walks, self.speaks) = (fixture, walks, speaks)
        }
        func listing() async throws -> [UIEntry] { [] }
        func panes(name: String, state: JSON) async throws -> PaneTree { throw NotWritable() }
        func snapshot() async throws -> String { fixture["copy"]?.string ?? "" }
        func library() async throws -> [String: String] { [:] }

        func answer(_ request: ServerRequest) async throws -> HTTPAnswer {
            asked.append(request.method + " " + request.path + (request.query.map { "?" + $0 } ?? ""))
            guard speaks else { return HTTPAnswer(status: 404, body: Data("{\"error\":\"not here\"}".utf8)) }
            let mark = fixture["mark"]?.string ?? ""
            if request.path == "/api/sync-nodes" {
                let body = try JSON.parse(request.body ?? Data())
                var nodes: [String: JSON] = [:]
                for h in body["want"]?.array ?? [] { if let h = h.string, let n = fixture["nodes"]?[h] { nodes[h] = n } }
                let out: JSON = ["root": body["root"] ?? .null, "nodes": .object(nodes)]
                return HTTPAnswer(status: 200, body: Data(out.serialized.utf8))
            }
            let kind = walks ? "walk" : "difference"
            return HTTPAnswer(
                status: 200, headers: ["graph-sync": kind, "graph-mark": mark],
                body: Data((fixture[kind]?.string ?? "").utf8))
        }
    }

    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-sync-\(UUID().uuidString)")
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    /// A session whose copy is the fixture's, at its version.
    private func session(_ server: Syncing) throws -> (Session, OfflineCache) {
        let fixture = try Fixtures.json("sync")
        let cache = OfflineCache(directory: dir)
        try cache.saveSnapshot(try XCTUnwrap(fixture["copy"]?.string), version: fixture["version"]?.string)
        return (Session(transport: server, core: Core(), cache: cache), cache)
    }

    /// The root of the facts of the copy kept.
    private func keptRoot(_ cache: OfflineCache) throws -> String? {
        let core = Core()
        try core.load(snapshot: try XCTUnwrap(cache.snapshot))
        return try core.syncRoot()
    }

    func testTheFastPathBringsTheCopyToTheServersInOneAnswer() async throws {
        let fixture = try Fixtures.json("sync")
        let server = Syncing(fixture)
        let (s, cache) = try session(server)
        XCTAssertNotEqual(try keptRoot(cache), fixture["root"]?.string)
        await s.sync(quietly: true)
        XCTAssertEqual(server.asked.count, 1, "one answer: \(server.asked)")
        XCTAssertTrue(server.asked[0].hasPrefix("GET /api/sync?"))
        XCTAssertTrue(server.asked[0].contains("root="), "asked by the copy's mark")
        XCTAssertEqual(cache.snapshotVersion, fixture["mark"]?.string, "the copy is of the server's mark")
        XCTAssertEqual(try keptRoot(cache), fixture["root"]?.string, "and holds the server's facts")
    }

    func testAWalkAsksOnlyForTheNodesItLacks() async throws {
        let fixture = try Fixtures.json("sync")
        let server = Syncing(fixture, walks: true)
        let (s, cache) = try session(server)
        await s.sync(quietly: true)
        XCTAssertGreaterThan(server.asked.count, 1)
        XCTAssertLessThanOrEqual(server.asked.count, 6, "a round a level: \(server.asked)")
        XCTAssertEqual(try keptRoot(cache), fixture["root"]?.string)
        XCTAssertEqual(cache.snapshotVersion, fixture["mark"]?.string)
    }

    func testTheCoreInUseIsReplacedByTheOneThatTookTheDifference() async throws {
        let fixture = try Fixtures.json("sync")
        let (s, _) = try session(Syncing(fixture))
        s.hasGraph = true
        let before = await s.readied()
        XCTAssertNotNil(before)
        await s.sync(quietly: true)
        XCTAssertEqual(s.loaded?.version, fixture["mark"]?.string)
        let root = try await s.graph.ask { try $0.syncRoot() }
        XCTAssertEqual(root, fixture["root"]?.string, "the core in use holds the server's graph")
    }

    func testAServerThatSpeaksNoneIsCopiedWholeAsBefore() async throws {
        let fixture = try Fixtures.json("sync")
        let server = Syncing(fixture, speaks: false)
        let (s, cache) = try session(server)
        try cache.saveSnapshot("{}", version: nil)
        await s.sync(quietly: true)
        XCTAssertEqual(cache.snapshot, fixture["copy"]?.string, "the snapshot, whole")
    }
}

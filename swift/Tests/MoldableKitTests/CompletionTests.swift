import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// An object wanted and a field that completes among many, in the SwiftUI port
/// (ticket:c425d2f6), over the fixtures (the core makes the trees on the device, as in
/// `PortTests`).
/// A server that answers the graph function `options` (`answer`), or does not.
final class Completing: Transport, @unchecked Sendable {
    let inner: Transport
    var answer: JSON? = ["result": ["options": [["value": "p500", "text": "Grace Hopper"]], "total": 1]]
    var asked: [[URLQueryItem]] = []
    init(_ inner: Transport) { self.inner = inner }
    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func panes(name: String, state: JSON) async throws -> PaneTree { try await inner.panes(name: name, state: state) }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }
    func read(_ path: String, _ query: [URLQueryItem]) async throws -> JSON {
        guard path == "/api/graph" else { throw NotWritable() }
        asked.append(query)
        guard let answer else { throw HTTPTransport.Refused(status: 403, message: "this capability may not read the whole graph") }
        return answer
    }
}

@MainActor
final class CompletionTests: XCTestCase {
    func session() async throws -> Session {
        let core = try Fixtures.core()
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let s = Session(transport: LocalTransport(core: core, documents: docs), core: try Fixtures.core())
        await s.refreshListing()
        return s
    }

    /// The commands every table has for an object that is pointed at — name it, give the
    /// command up, take the one offered — are run through the one loop, and their
    /// effects are the session's (ticket:c425d2f6): the banner's buttons name them.
    func testTheCommandsOfAnObjectWantedAreRunThroughTheLoop() async throws {
        let s = try await session()
        await s.show("own")
        await s.run(["clear-slot", "who"])
        await s.run(["pick"])
        XCTAssertEqual(s.accepting, "person")
        await s.run(["accept-name"])
        XCTAssertEqual(s.asking?.fields.map(\.arg), ["who"], "named in a sheet of the one field")
        XCTAssertEqual(s.accepting, "person")
        s.cancelSheet()
        await s.run(["accept-cancel"])
        XCTAssertNil(s.wanted, "given up")
        XCTAssertEqual(s.state["who"], .null)
        // the one offered is taken by its command too
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]
        await s.run(["pick"])
        await s.gesture("select", on: grace)
        await s.run(["clear-slot", "who"])
        await s.run(["pick"])
        XCTAssertEqual(s.wanted?.offered?["object"], "grace")
        await s.run(["accept-default"])
        XCTAssertNil(s.wanted)
        XCTAssertEqual(s.state["who"], "grace")
        // with nothing wanted they do nothing
        await s.run(["accept-cancel"])
        await s.run(["accept-name"])
        XCTAssertNil(s.asking)
        XCTAssertEqual(s.state["who"], "grace")
    }

    /// What a searchable picker lists for a field that completes among many (ticket:c425d2f6):
    /// those that fit what was typed, found by the core as the store finds them.
    func testAFieldOfManyOptionsIsSearchedByTheCore() async throws {
        let s = try await session()
        let options = JSON.array(
            (0..<120).map { i in ["value": .string("p\(i)"), "text": .string(i == 77 ? "Grace Hopper" : "Person \(i)")] })
        let all = await s.completions(of: options, for: "")
        XCTAssertEqual(all.total, 120)
        XCTAssertEqual(all.options.count, 50, "the first of them: the rest are typed for")
        XCTAssertEqual(all.options.first?["value"], "p0")
        let found = await s.completions(of: options, for: "hopper GRACE")
        XCTAssertEqual(found.options.map { $0["value"]?.string }, ["p77"])
        XCTAssertEqual(found.total, 1)
        let said1 = await s.completions(of: options, for: "person 11")
        XCTAssertEqual(
            said1.options.map { $0["value"]?.string },
            ["p11", "p110", "p111", "p112", "p113", "p114", "p115", "p116", "p117", "p118", "p119"])
        let said2 = await s.completions(of: options, for: "p77")
        XCTAssertEqual(said2.options.first?["text"], "Grace Hopper", "by its value")
        let said3 = await s.completions(of: options, for: "nobody")
        XCTAssertEqual(said3.total, 0)
    }

    /// Online, a field that completes among more than it was sent asks the server what
    /// fits — the graph function `options`, as the browser's field does — and the pane's
    /// own options are searched only where the server is not asked or does not answer
    /// (ticket:77a985ee).
    func testAFieldOfManyOptionsAsksTheServerWhatFits() async throws {
        let core = try Fixtures.core()
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-completing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let inputs = try Fixtures.inputs
        let local = LocalTransport(
            core: core, documents: docs, snapshot: try XCTUnwrap(inputs["snapshot"]).serialized,
            library: (inputs["library"]?.object ?? [:]).compactMapValues(\.string))
        let server = Completing(local)
        let flaky = Flaky(server)
        let s = Session(transport: flaky, core: Core(), cache: OfflineCache(directory: dir))
        await s.sync()
        await s.show("own")
        let options = JSON.array((0..<120).map { i in ["value": .string("p\(i)"), "text": .string("Person \(i)")] })
        let query = "[:find ?p :where [?p :entity/isa \"person\"]]"
        let gadget: JSON = [
            "class": "text-field", "strict": true, "options": options,
            "complete": ["q": .string(query), "in": ["ada"], "total": 120],
        ]

        // the server's answer: one the pane did not come with
        let found = await s.completions(asking: gadget, for: "hopper")
        XCTAssertEqual(found.options.map { $0["value"]?.string }, ["p500"])
        XCTAssertEqual(found.total, 1)
        let asked = try XCTUnwrap(server.asked.last)
        XCTAssertEqual(asked.first { $0.name == "fn" }?.value, "options")
        XCTAssertEqual(
            try JSON.parse(Data((asked.first { $0.name == "args" }?.value ?? "").utf8)),
            [.string(query), ["ada"], ["text": "hopper"]], "the query, its inputs and what was typed: the limit is the server's")

        // the server does not answer (a token that may not read the whole graph): the pane's
        server.answer = nil
        let refused = await s.completions(asking: gadget, for: "person 11")
        XCTAssertEqual(refused.total, 11)
        XCTAssertEqual(refused.options.first?["value"], "p11")
        XCTAssertEqual(server.asked.count, 2)

        // a gadget that names no query is all there is: nothing is asked
        server.answer = ["result": ["options": [], "total": 0]]
        let whole = await s.completions(asking: ["class": "text-field", "options": options], for: "person 11")
        XCTAssertEqual(whole.total, 11)
        XCTAssertEqual(server.asked.count, 2)

        // what is shown was drawn from the copy: the server is not asked as it is typed
        flaky.down = true
        await s.show("own")
        XCTAssertTrue(s.offline)
        let offline = await s.completions(asking: gadget, for: "person 11")
        XCTAssertEqual(offline.total, 11)
        XCTAssertEqual(server.asked.count, 2)
    }
}

import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// An object wanted and a field that completes among many, in the SwiftUI port
/// (ticket:c425d2f6), over the fixtures (the core makes the trees on the device, as in
/// `PortTests`).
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
        let all = s.completions(of: options, for: "")
        XCTAssertEqual(all.total, 120)
        XCTAssertEqual(all.options.count, 50, "the first of them: the rest are typed for")
        XCTAssertEqual(all.options.first?["value"], "p0")
        let found = s.completions(of: options, for: "hopper GRACE")
        XCTAssertEqual(found.options.map { $0["value"]?.string }, ["p77"])
        XCTAssertEqual(found.total, 1)
        XCTAssertEqual(
            s.completions(of: options, for: "person 11").options.map { $0["value"]?.string },
            ["p11", "p110", "p111", "p112", "p113", "p114", "p115", "p116", "p117", "p118", "p119"])
        XCTAssertEqual(s.completions(of: options, for: "p77").options.first?["text"], "Grace Hopper", "by its value")
        XCTAssertEqual(s.completions(of: options, for: "nobody").total, 0)
    }
}

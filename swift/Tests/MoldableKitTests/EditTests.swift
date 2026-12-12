import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// A value edited in place (ticket 47b81678): an `:edit` pane's view holds the value,
/// and the session gives it to the pane's command.
@MainActor
final class EditTests: XCTestCase {
    func session() async throws -> Session {
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let s = Session(transport: LocalTransport(core: try Fixtures.core(), documents: docs), core: try Fixtures.core())
        await s.refreshListing()
        return s
    }

    /// A value edited in place (`:edit`): what its view's gadget holds is given to the
    /// pane's command, the new value last, and the tree is drawn again from the slot.
    func testAValueEditedInPlaceRunsItsCommand() async throws {
        let s = try await session()
        await s.show("own")
        let pane = try XCTUnwrap(s.editing(live: "held/value"))
        XCTAssertEqual(pane.tag, "edit")
        XCTAssertEqual(pane["changed"], ["set-slot", "word"])
        XCTAssertEqual(pane.children.first?["gadget"]?["live"], "held/value")
        XCTAssertFalse(s.uncommitted(live: "held/value"))
        // typed: held, and nothing is run
        s.setLive("held/value", "engine")
        XCTAssertTrue(s.uncommitted(live: "held/value"))
        XCTAssertEqual(s.state["word"], .null)
        // given: the command runs with it, and what was held is let go
        await s.commit(live: "held/value")
        XCTAssertEqual(s.state["word"], "=engine")
        XCTAssertNil(s.live["held/value"])
        XCTAssertEqual(s.editing(live: "held/value")?["value"], "engine")
        XCTAssertEqual(s.editing(live: "held/value")?.children.first?["gadget"]?["value"], "engine")
        XCTAssertFalse(s.uncommitted(live: "held/value"))
        // what it was drawn with, given again, runs nothing
        s.setLive("held/value", "engine")
        await s.commit(live: "held/value")
        XCTAssertNil(s.live["held/value"])
        // a name no pane edits (a sheet's gadget) is left as it is
        s.setLive("arg-9/value", "x")
        await s.commit(live: "arg-9/value")
        XCTAssertEqual(s.live["arg-9/value"], "x")
        XCTAssertEqual(s.state["word"], "=engine")
    }
}

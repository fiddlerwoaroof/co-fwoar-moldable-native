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
        XCTAssertNil(s.held("held/value"))
        XCTAssertEqual(s.editing(live: "held/value")?["value"], "engine")
        XCTAssertEqual(s.editing(live: "held/value")?.children.first?["gadget"]?["value"], "engine")
        XCTAssertFalse(s.uncommitted(live: "held/value"))
        // what it was drawn with, given again, runs nothing
        s.setLive("held/value", "engine")
        await s.commit(live: "held/value")
        XCTAssertNil(s.held("held/value"))
        // a name no pane edits (a sheet's gadget) is left as it is
        s.setLive("arg-9/value", "x")
        await s.commit(live: "arg-9/value")
        XCTAssertEqual(s.held("arg-9/value"), "x")
        XCTAssertEqual(s.state["word"], "=engine")
    }

    /// One whose value a source holds (ticket dce27dd6): the pane says what the query
    /// found, and its command is given that before the new value.
    func testAValueReadFromASourceIsChangedFromWhatIsHeld() async throws {
        let s = try await session()
        await s.show("own")
        let pane = try XCTUnwrap(s.editing(live: "year/value"))
        XCTAssertEqual(pane["value"], "1815")
        XCTAssertEqual(pane["changed"], ["change", "ada", ":person/born", .value("1815")])
        XCTAssertEqual(pane.children.first?["gadget"]?["value"], "1815")
        XCTAssertFalse(s.uncommitted(live: "year/value"))
        s.setLive("year/value", "1816")
        XCTAssertTrue(s.uncommitted(live: "year/value"))
        // given, it is the change effect: here there is no server to post it to, and
        // that is said rather than written without its scope (ticket 0a13abf5)
        await s.commit(live: "year/value")
        await s.outbox.quiet()
        XCTAssertTrue(s.notice?.contains("no server here: this needs the server") == true, s.notice ?? "nothing said")
    }

    /// The sheet that asks for a change follows the fields that decide how its new value
    /// is asked for (ticket 9f5e3fee): accepted while one of them holds something other
    /// than what the sheet was made with, it is made again and stays, what was typed kept.
    func testASheetFollowsTheFieldsThatDecideHowAValueIsAskedFor() async throws {
        let s = try await session()
        await s.show("own")
        await s.run(["change", .value("ada")])
        let asking = try XCTUnwrap(s.asking)
        XCTAssertEqual(asking.reads["attribute"], "arg-1/value")
        XCTAssertEqual(asking.decided, ["arg-0/value": "ada", "arg-1/value": ""])
        XCTAssertFalse(s.sheetIsStale)
        s.setLive("arg-1/value", ":person/born")
        s.setLive("arg-2/value", "1815")
        XCTAssertTrue(s.sheetIsStale)
        await s.acceptSheet()
        let again = try XCTUnwrap(s.asking, "made again, not accepted")
        XCTAssertEqual(again.decided, ["arg-0/value": "ada", "arg-1/value": ":person/born"])
        XCTAssertEqual(s.held("arg-1/value"), ":person/born")
        XCTAssertEqual(s.held("arg-2/value"), "1815")
        XCTAssertFalse(s.sheetIsStale)
        s.cancelSheet()
        XCTAssertNil(s.asking)
    }
}

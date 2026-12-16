import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// The palette and the history of presentations in the SwiftUI port, over the fixtures
/// (the core makes the trees on the device, as in `PortTests`).
@MainActor
final class PaletteTests: XCTestCase {
    func session() async throws -> Session {
        let core = try Fixtures.core()
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let s = Session(transport: LocalTransport(core: core, documents: docs), core: try Fixtures.core())
        await s.refreshListing()
        return s
    }

    /// Every command by name (the palette), and the object last pointed at offered to
    /// the next command that wants one (the history of presentations): both are the
    /// command loop's, and the port only shows and asks.
    func testThePaletteRunsACommandByNameAndOffersTheObjectLastPointedAt() async throws {
        let s = try await session()
        await s.show("own")
        await s.run(["clear-slot", "who"])
        // the command's effect opens the palette; it lists what the loop lists
        await s.run(["command-palette"])
        XCTAssertTrue(s.paletteOpen)
        let all = await s.paletteEntries().compactMap { $0["command"]?.string }
        XCTAssertTrue(all.contains("pick"))
        XCTAssertTrue(all.contains("show-home"))
        XCTAssertFalse(all.contains("sheet-accept"), "a gadget's own command is not offered by name")
        XCTAssertFalse(all.contains("command-palette"))
        let said1 = await s.paletteEntries("whom they know")
        XCTAssertEqual(said1.compactMap { $0["command"]?.string }, ["pick"])
        let said2 = await s.paletteEntries("show-home")
        XCTAssertEqual(said2.first?["key"], "⇧⌘H")
        await s.acceptPalette("  ")
        XCTAssertTrue(s.paletteOpen, "nothing typed: nothing is run")
        // accepted, the first it finds is run as its key would run it: the object it
        // lacks is pointed at — and nothing has been pointed at yet, so none is offered
        await s.acceptPalette("whom they know")
        XCTAssertFalse(s.paletteOpen)
        XCTAssertEqual(s.accepting, "person")
        XCTAssertNil(s.wanted?.offered)
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]
        await s.gesture("select", on: grace)
        XCTAssertEqual(s.state["who"], "grace")
        let pointedAt = try await s.room.ask { try $0.presented() }
        XCTAssertEqual(pointedAt.first?["object"], "grace", "what answered it was pointed at")
        // the next command that wants a person is offered her; she is not taken unasked
        await s.run(["clear-slot", "who"])
        await s.runFromPalette("pick")
        XCTAssertEqual(s.accepting, "person")
        XCTAssertEqual(s.wanted?.offered?["object"], "grace")
        XCTAssertEqual(s.wanted?.offeredTitle, "Grace Hopper")
        XCTAssertEqual(s.state["who"], .null)
        // the palette does not open over an object being pointed at
        await s.run(["command-palette"])
        XCTAssertFalse(s.paletteOpen)
        XCTAssertEqual(s.accepting, "person")
        await s.takeOffered()
        XCTAssertNil(s.wanted)
        XCTAssertEqual(s.state["who"], "grace")
        // a place is no person: nothing of the history fits, nothing is offered
        let s2 = try await session()
        await s2.show("own")
        let london: JSON = ["eid": 5, "type": "place", "title": "London", "object": "london", "ns": "place"]
        await s2.run(["describe", "object"], given: ["object": london])
        await s2.run(["pick"])
        XCTAssertEqual(s2.accepting, "person")
        XCTAssertNil(s2.wanted?.offered)
        s2.cancelWanted()
        await s2.run(["inspect"])
        XCTAssertEqual(s2.wanted?.offered?["object"], "london", "an entity is wanted: the place fits")
    }

    /// The palette's list walked with the arrow keys (ticket:c033c876): the step is the
    /// command loop's, and Return runs the row it left the selection on, not the first.
    func testThePalettesSelectionIsMovedByTheLoopAndReturnRunsTheRowSelected() async throws {
        let s = try await session()
        await s.show("own")
        await s.run(["clear-slot", "who"])
        await s.run(["command-palette"])
        let all = await s.paletteEntries().compactMap { $0["command"]?.string }
        XCTAssertGreaterThan(all.count, 2)
        // from none: down is the first, up the last; past an end it goes round
        let said3 = await s.paletteStep("", selected: nil, by: 1)
        XCTAssertEqual(said3, 0)
        let said4 = await s.paletteStep("", selected: nil, by: -1)
        XCTAssertEqual(said4, all.count - 1)
        let said5 = await s.paletteStep("", selected: 0, by: 1)
        XCTAssertEqual(said5, 1)
        let said6 = await s.paletteStep("", selected: all.count - 1, by: 1)
        XCTAssertEqual(said6, 0)
        let said7 = await s.paletteStep("", selected: 0, by: -1)
        XCTAssertEqual(said7, all.count - 1)
        let said8 = await s.paletteStep("no such command at all", selected: nil, by: 1)
        XCTAssertNil(said8)
        // nothing typed and none selected: nothing is run; a row past the list: nothing
        await s.acceptPalette("")
        XCTAssertTrue(s.paletteOpen)
        await s.acceptPalette("", selected: all.count)
        XCTAssertTrue(s.paletteOpen)
        // nothing typed, but the arrows went down to a row: Return runs it
        let at = try XCTUnwrap(all.firstIndex(of: "pick"))
        var selected: Int?
        for _ in 0...at { selected = await s.paletteStep("", selected: selected, by: 1) }
        XCTAssertEqual(selected, at)
        await s.acceptPalette("", selected: selected)
        XCTAssertFalse(s.paletteOpen)
        XCTAssertEqual(s.accepting, "person", "the row selected was run, as its key would run it")
        s.cancelWanted()
        // a command bound to several chords shows its first in a menu
        let palette: JSON = ["doc": "Run a command by name", "menu": "Go", "keys": ["cmd+shift+p", "cmd+/"]]
        let table: JSON = ["commands": ["command-palette": palette]]
        XCTAssertEqual(TableCommand.menus(in: table).first?.items.first?.keys, "cmd+shift+p")
    }
}

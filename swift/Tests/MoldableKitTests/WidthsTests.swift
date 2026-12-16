import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// How wide a table's columns and a drill-down's panes are drawn (ticket:69c71ea7).
final class WidthsTests: XCTestCase {
    func testAColumnIsNoWiderThanWhatItHolds() {
        XCTAssertEqual(Widths.columns(natural: [80, 120], least: [60, 60], room: 900), [80, 120])
    }

    func testTheWidestColumnGivesWayFirst() throws {
        let w = try XCTUnwrap(Widths.columns(natural: [100, 900], least: [60, 140], room: 300))
        XCTAssertEqual(w[0], 100, accuracy: 0.1)
        XCTAssertEqual(w[1], 200, accuracy: 0.1)
    }

    func testColumnsThatCannotFitAreNotSqueezed() {
        XCTAssertNil(Widths.columns(natural: [300, 300, 300], least: [140, 140, 140], room: 300))
    }

    func testPanesShareTheRoomWithinReason() {
        XCTAssertEqual(Widths.panes(set: [nil], room: 1300, least: 340, most: 608), [608])
        XCTAssertEqual(Widths.panes(set: [nil, nil], room: 1000, least: 340, most: 608), [500, 500])
        XCTAssertEqual(Widths.panes(set: [nil, nil, nil], room: 800, least: 340, most: 608), [340, 340, 340])
        XCTAssertEqual(Widths.panes(set: [300, nil], room: 800, least: 340, most: 608), [300, 500])
    }

    func testPaneWidthsAreKept() {
        var w = PaneWidths()
        w.byKind = ["ticket": 420, "work": 380]
        XCTAssertEqual(PaneWidths(rawValue: w.rawValue), w)
    }

    #if os(macOS)
    /// The value of a narrow table's row is on the screen: its columns take what there is.
    func testAFactsTableShowsItsValuesInANarrowPane() throws {
        let rows: [JSON] = [[":entity/isa", "a"], [":ticket/assignee", "me, parts done by my agents and some more words than fit"]]
        let sizes = MacTable.Sizes(columns: ["attribute", "value"], rows: rows)
        let w = try XCTUnwrap(sizes.widths(in: 320))
        XCTAssertLessThanOrEqual(w.reduce(0, +) + MacTable.Sizes.sides + 2 * MacTable.Sizes.between, 320.5)
        XCTAssertGreaterThan(w[1], 90)
    }
    #endif
}

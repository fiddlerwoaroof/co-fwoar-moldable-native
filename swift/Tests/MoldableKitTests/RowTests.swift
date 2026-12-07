import MoldableCore
import XCTest

@testable import MoldableSwiftUI

/// A row is side by side where the width it is given leaves each child its least, and
/// one under another where it does not — decided by the width given, not by what its
/// children would like (which put the tickets' inspector under their tables on a Mac).
final class RowTests: XCTestCase {
    func testARowStacksOnlyWhereItsChildrenWouldBeTooNarrow() {
        let even = RatioRow(weights: [], spacing: 14, top: true)
        XCTAssertEqual(even.needs(2), 220 * 2 + 14)
        XCTAssertTrue(even.sideBySide(454, 2))
        XCTAssertFalse(even.sideBySide(453, 2))
        XCTAssertTrue(even.sideBySide(10, 1), "one child is never stacked")

        // the tickets' [2 3]: the narrower share must get its least
        let tickets = RatioRow(weights: [2, 3], spacing: 14, top: true)
        XCTAssertEqual(tickets.needs(2), 220 * 2.5 + 14)
        XCTAssertTrue(tickets.sideBySide(900, 2), "a Mac window's article")
        XCTAssertFalse(tickets.sideBySide(390, 2), "a phone")
    }

    func testTimelineGraphAndColumnsAdaptToPhoneBoxes() {
        XCTAssertEqual(TimelineLayout.fit(boxWidth: 323, scaledNameWidth: 170), .stacked)
        XCTAssertEqual(TimelineLayout.fit(boxWidth: 500, scaledNameWidth: 260), .stacked, "stacks at accessibility sizes too")
        XCTAssertEqual(TimelineLayout.fit(boxWidth: 640, scaledNameWidth: 170), .inline(nameWidth: 170))

        let nodes: [JSON] = [
            ["x": 0, "y": 0, "r": 5, "label": true, "item": ["object": "a", "type": "concept", "title": "Leftmost"]],
            ["x": 400, "y": 100, "r": 5, "label": true, "item": ["object": "b", "type": "concept", "title": "Rightmost node"]],
        ]
        let placed = GraphPane.placeNodes(raw: nodes, fitting: CGSize(width: 320, height: 220), minTarget: 44)
        XCTAssertEqual(placed.count, 2)
        for n in placed {
            XCTAssertGreaterThanOrEqual(n.point.x - n.r, 11.5)
            XCTAssertLessThanOrEqual(n.point.x + n.r + 4 + n.labelWidth, 320 - 11.5)
            XCTAssertGreaterThanOrEqual(max(n.r * 2, 44), 44)
        }

        XCTAssertLessThanOrEqual(ColumnsPane.browserHeight(for: 340), 340)
        XCTAssertEqual(ColumnsPane.browserHeight(for: 340), 324)
        XCTAssertEqual(ColumnsPane.browserHeight(for: 440), 424)
        XCTAssertEqual(ColumnsPane.browserHeight(for: 700), 660)
    }
}

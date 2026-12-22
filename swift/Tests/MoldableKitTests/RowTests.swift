import MoldableCore
import XCTest

@testable import MoldableSwiftUI

/// A row is laid out as its pane says: children at their own widths unless it shares
/// the width out, and wrapping onto further lines only where it names a least width its
/// box cannot give every child — decided by the width given, not by what its children would like
/// (which put the tickets' inspector under their tables on a Mac).
final class RowTests: XCTestCase {
    func testARowStacksOnlyWhereItNamesALeastWidthItCannotGive() {
        let plain = RatioRow(weights: nil, spacing: 14, top: true)
        XCTAssertEqual(plain.needs(3), 0, "a row keeps no room for its children")
        XCTAssertTrue(plain.sideBySide(10, 3), "and is never stacked")

        let even = RatioRow(weights: nil, spacing: 14, top: true, least: 220)
        XCTAssertEqual(even.needs(2), 220 * 2 + 14)
        XCTAssertTrue(even.sideBySide(454, 2))
        XCTAssertFalse(even.sideBySide(453, 2))
        XCTAssertTrue(even.sideBySide(10, 1), "one child is never stacked")

        // the tickets' [2 3]: each child asks for its least, whatever its share
        let tickets = RatioRow(weights: [2, 3], spacing: 14, top: true, least: 220)
        XCTAssertEqual(tickets.needs(2), 220 * 2 + 14)
        XCTAssertTrue(tickets.sideBySide(900, 2), "a Mac window's article")
        XCTAssertFalse(tickets.sideBySide(390, 2), "a phone")

        // children a line has no room for go onto the next, and a line's children share it
        let three = RatioRow(weights: [1, 3, 1], spacing: 10, top: true, least: 100)
        XCTAssertEqual(three.lines(320, 3), [0..<3])
        XCTAssertEqual(three.lines(319, 3), [0..<2, 2..<3], "cell by cell, not all at once")
        XCTAssertEqual(three.lines(150, 3), [0..<1, 1..<2, 2..<3])
        XCTAssertEqual(three.widths(250, liking: [0, 0, 0], line: 0..<2), [60, 180])
        XCTAssertEqual(three.widths(250, liking: [0, 0, 0], line: 2..<3), [250])
        XCTAssertEqual(plain.lines(10, 3), [0..<3])
        XCTAssertTrue(RatioRow(weights: [2, 3], spacing: 14, top: true).sideBySide(390, 2), "shares alone never stack")
    }

    func testARowsChildrenAreAsWideAsTheyLikeUnlessItSharesItsWidth() {
        let plain = RatioRow(weights: nil, spacing: 10, top: true)
        XCTAssertEqual(plain.widths(500, liking: [80, 60, 100]), [80, 60, 100], "what each would like, the rest left over")
        XCTAssertEqual(plain.widths(130, liking: [80, 60, 100]), [36.666666666666664, 27.5, 45.833333333333336], "narrowed in proportion")
        XCTAssertEqual(RatioRow(weights: [1, 3], spacing: 10, top: true).widths(410, liking: [0, 0]), [100, 300])
        XCTAssertEqual(
            RatioRow(weights: nil, spacing: 10, top: true, least: 50).widths(410, liking: [0, 0]), [200, 200],
            "a least width shares the line equally")

        // where room is left over, :distribute says where the children stand
        func placing(_ d: RatioRow.Distribute) -> [CGFloat] {
            let p = RatioRow(weights: nil, spacing: 10, top: true, distribute: d).placing(500, widths: [80, 60, 100])
            return [p.start, p.gap]
        }
        XCTAssertEqual(placing(.start), [0, 10])
        XCTAssertEqual(placing(.center), [120, 10])
        XCTAssertEqual(placing(.end), [240, 10])
        XCTAssertEqual(placing(.between), [0, 130])
    }

    func testARowReadsItsLayoutFromItsPane() {
        let row = RowPane.layout(
            [
                "align": "top", "distribute": "between", "ratio": [2, 3], "gap": ["length": "0.5rem", "amount": "0.5", "unit": "rem"],
                "min": ["length": "13rem", "amount": "13", "unit": "rem"],
            ], top: true, em: 16)
        XCTAssertEqual(row.weights, [2, 3])
        XCTAssertEqual(row.spacing, 8)
        XCTAssertEqual(row.least, 208)
        XCTAssertEqual(row.distribute, .between)
        let plain = RowPane.layout(["align": "top", "distribute": "start"], top: true)
        XCTAssertNil(plain.weights)
        XCTAssertNil(plain.least)
        XCTAssertEqual(plain.spacing, 19.2, "the core's gap where the row names none: 1.2rem")
        XCTAssertTrue(row.grows)
    }

    /// A `:row` with a least width lays its children out as the web's flex cells: each
    /// its least, and what is over shared by the shares — so a ticket's head (kind, id,
    /// its Status menu: [1 1 4], 13rem) never squeezes the kind and id below their least.
    func testARowsChildrenGrowFromTheirLeastAsTheWebsDo() {
        let head = RatioRow(weights: [1, 1, 4], spacing: 10, top: true, least: 100, grows: true)
        XCTAssertEqual(head.widths(380, liking: [0, 0, 0]), [110, 110, 140])
        XCTAssertEqual(head.widths(250, liking: [0, 0, 0], line: 0..<2), [120, 120])
        XCTAssertEqual(head.widths(250, liking: [0, 0, 0], line: 2..<3), [250])
        let semantic = RatioRow(weights: [1, 1, 4], spacing: 10, top: true, least: 100)
        XCTAssertEqual(semantic.widths(380, liking: [0, 0, 0]), [60, 60, 240], "a combinator shares the whole line")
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

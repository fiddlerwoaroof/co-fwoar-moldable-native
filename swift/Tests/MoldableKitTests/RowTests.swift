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
}

import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// A form drawn as a section (ticket 3ec6ecec, facts#45b75575): the values asked for are its
/// rows, and the groups of actions among its parts stand at its foot, in their order.
final class FormLayoutTests: XCTestCase {
    func testTheValuesAreRowsAndTheActionsStandAtTheFoot() {
        let pane = JSON.object([
            "tag": .string("form"),
            "children": .array([
                .object(["tag": .string("input"), "label": .string("look for")]),
                .object(["tag": .string("actions"), "label": .string("How to look")]),
                .object(["tag": .string("choose"), "label": .string("Start from")]),
            ]),
        ])
        let parts = FormLayout(pane: pane)
        XCTAssertEqual(parts.rows.map(\.tag), ["input", "choose"])
        XCTAssertEqual(parts.actions.map { $0["label"]?.string }, ["How to look"])
    }

    func testAFormOfActionsAloneHasNoRows() {
        let pane = JSON.object(["tag": .string("form"), "children": .array([.object(["tag": .string("actions")])])])
        XCTAssertTrue(FormLayout(pane: pane).rows.isEmpty)
    }
}

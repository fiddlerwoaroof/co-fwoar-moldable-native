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

/// A group of actions drawn as the platform draws one (ticket 3ec6ecec, facts#dc1408f0): what
/// may go into its overflow menu is its buttons that are not the principal one — which its
/// button says (`primary`), not its place — taken from the end, the row in its order.
final class ActionsLayoutTests: XCTestCase {
    private func button(_ label: String, primary: Bool = false) -> JSON {
        var gadget: [String: JSON] = ["class": .string("push-button"), "label": .string(label)]
        if primary { gadget["primary"] = .bool(true) }
        return .object(["tag": .string("button"), "gadget": .object(gadget)])
    }

    private func labels(_ parts: [JSON]) -> [String] { parts.compactMap { $0["gadget"]?["label"]?.string } }

    func testThePrincipalOneNeverOverflows() {
        let pane = JSON.object([
            "tag": .string("actions"),
            "children": .array([button("Retry"), button("Approve", primary: true), button("Clean up")]),
        ])
        let layout = ActionsLayout(pane: pane)
        XCTAssertEqual(layout.overflowable, 2)
        XCTAssertEqual(layout.keeping, [0, 1, 2])
        XCTAssertEqual(labels(layout.row(keeping: 2).inline), ["Retry", "Approve", "Clean up"])
        XCTAssertTrue(layout.row(keeping: 2).overflow.isEmpty)
        XCTAssertEqual(labels(layout.row(keeping: 1).inline), ["Retry", "Approve"])
        XCTAssertEqual(labels(layout.row(keeping: 1).overflow), ["Clean up"])
        XCTAssertEqual(labels(layout.row(keeping: 0).inline), ["Approve"])
        XCTAssertEqual(labels(layout.row(keeping: 0).overflow), ["Retry", "Clean up"])
    }

    func testWhatIsNotAButtonStaysInTheRow() {
        let pane = JSON.object([
            "tag": .string("actions"),
            "children": .array([.object(["tag": .string("menu")]), button("hybrid")]),
        ])
        let row = ActionsLayout(pane: pane).row(keeping: 0)
        XCTAssertEqual(row.inline.map(\.tag), ["menu"])
        XCTAssertEqual(labels(row.overflow), ["hybrid"])
    }
}

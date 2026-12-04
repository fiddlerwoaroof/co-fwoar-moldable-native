import MoldableCore
import SwiftUI
import XCTest

@testable import MoldableSwiftUI

final class CommandsTests: XCTestCase {
    let table: JSON = [
        "commands": [
            "inspect": [
                "doc": "Inspect: its views", "args": [["object", "entity"]], "menu": "Object", "label": "Inspect",
                "keys": "cmd+opt+i",
            ],
            "describe": ["doc": "Describe: every fact", "args": [["object", "entity"]], "menu": "Object"],
            "show-home": ["doc": "Show the home page", "args": [], "menu": "Go", "label": "Home", "keys": "cmd+shift+h"],
            "set-slot": ["doc": "Put a value in a slot", "args": [["slot", "slot"]]],
        ]
    ]

    func testATableCommandThatNamesAMenuIsAnItemThere() {
        let menus = MenuCommand.menus(in: table)
        XCTAssertEqual(menus.map(\.menu), ["Go", "Object"], "by menu, in order of name")
        XCTAssertEqual(menus[1].items.map(\.title), ["Describe: every fact", "Inspect"], "its label, else its doc")
        XCTAssertEqual(menus[0].items.map(\.name), ["show-home"])
        XCTAssertFalse(menus.flatMap(\.items).contains { $0.name == "set-slot" }, "a command naming no menu is in none")
        XCTAssertTrue(menus[1].items[1].asks, "a command with arguments asks for them (an ellipsis)")
        XCTAssertFalse(menus[0].items[0].asks)
        XCTAssertTrue(MenuCommand.menus(in: nil).isEmpty)
    }

    func testAKeyIsThePlatformsShortcut() {
        func command(_ keys: String?) -> MenuCommand { MenuCommand(name: "c", title: "C", menu: "M", keys: keys, asks: false) }
        XCTAssertEqual(command("cmd+opt+i").shortcut, KeyboardShortcut("i", modifiers: [.command, .option]))
        XCTAssertEqual(command("Shift+Cmd+H").shortcut, KeyboardShortcut("h", modifiers: [.command, .shift]))
        XCTAssertNil(command(nil).shortcut)
        XCTAssertNil(command("cmd+hyper+x").shortcut, "a modifier it does not know is no shortcut")
        XCTAssertNil(command("cmd+tab").shortcut, "nor a key named by a word")
    }
}

final class FormTests: XCTestCase {
    func testAFormsButtonSendsWhatItsFieldsHold() throws {
        let send = Gadget([
            "class": "push-button", "label": "Add", "activate": ["schema-set"],
            "form": [
                ["field": "ident", "live": "form:s/ident", "value": ""],
                ["field": "kind", "live": "form:s/kind", "value": "value"],
                ["field": "many", "live": "form:s/many", "value": false, "toggle": true],
            ],
        ])
        let held = ["form:s/ident": ":person/born", "form:s/many": "true"]
        let command = try XCTUnwrap(send.sending { held[$0] }?.array)
        XCTAssertEqual(command.first, "schema-set")
        let last = try XCTUnwrap(command.last?.string)
        XCTAssertTrue(last.hasPrefix("="), "a plain value, as the browser marks it")
        let fields = try JSON.parse(String(last.dropFirst()))
        XCTAssertEqual(fields["ident"], ":person/born", "what the field holds")
        XCTAssertEqual(fields["kind"], "value", "else what it was drawn with")
        XCTAssertEqual(fields["many"], .bool(true), "a switch is true or false")
        XCTAssertNil(Gadget(["class": "push-button", "activate": ["x"]]).sending { _ in nil }, "a button with no form sends none")
    }
}

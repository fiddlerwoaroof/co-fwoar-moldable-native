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

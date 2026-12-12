import MoldableCore
import SwiftUI
import UniformTypeIdentifiers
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

    func testToolbarGroupsAndZeroArgSheetEllipsesComeFromTheTable() throws {
        // a bar's commands are the core's rows for the table (which, in what group and
        // order: `loop/toolbar`), each with what its command says of itself — as a
        // session has them (`Session.toolbarCommands`, of the table in force)
        let core = try Core()
        func bar(_ table: JSON) throws -> [TableCommand] { TableCommand.toolbar(try core.toolbar(table: table), in: table) }
        func group(_ name: String, _ table: JSON) throws -> [TableCommand] { try bar(table).filter { $0.toolbar == name } }
        func groups(_ table: JSON) throws -> [String] {
            try bar(table).reduce(into: []) { all, c in if let g = c.toolbar, all.last != g { all.append(g) } }
        }
        let richTable: JSON = [
            "commands": [
                "edit-current": [
                    "doc": "Edit this page", "args": [], "sheet": true,
                    "menu": "Page", "toolbar": "page", "label": "Edit Page",
                    "symbol": "square.and.pencil", "keys": "cmd+e", "order": 10,
                ],
                "share-current": [
                    "doc": "Share this page", "args": [], "sheet": true,
                    "menu": "Page", "toolbar": "page", "label": "Share Page",
                    "symbol": "square.and.arrow.up", "order": 20,
                ],
                "annotate": [
                    "doc": "Annotate a passage", "args": [["page", "entity"]], "sheet": true,
                    "toolbar": "annotate", "label": "Annotate a Passage", "short-label": "Annotate",
                    "id": "app.annotate",
                    "symbol": "pencil.and.scribble", "keys": "cmd+shift+m", "order": 10,
                ],
            ]
        ]
        let menus = TableCommand.menus(in: richTable)
        XCTAssertEqual(menus.map(\.menu), ["Page"])
        XCTAssertEqual(menus[0].items.map(\.menuTitle), ["Edit Page…", "Share Page…"], ":sheet true adds ellipsis on 0-arg commands")

        let pageGroup = try group("page", richTable)
        XCTAssertEqual(pageGroup.map(\.name), ["edit-current", "share-current"])
        XCTAssertEqual(pageGroup.first?.shortTitle, "Edit Page")
        XCTAssertNil(pageGroup.first?.customID)
        XCTAssertEqual(pageGroup.first?.symbol, "square.and.pencil")
        XCTAssertEqual(pageGroup.first?.barShortcut, BarShortcut("e", modifiers: .command))
        XCTAssertNil(pageGroup.first?.toolbarShortcut, "a command in a menu has its key there, not on the toolbar too")

        // the groups, by name, the frame's own last; one a shown document's command names
        // is among them while its table is in force (the document's over the frame's)
        XCTAssertEqual(try groups(richTable), ["annotate", "page"])
        var shown = richTable
        if case .object(var top) = shown, case .object(var commands)? = top["commands"] {
            commands["command-palette"] = ["doc": "Run a command by name", "toolbar": "primary", "symbol": "command"]
            commands["start-over"] = ["doc": "Start over", "toolbar": "recipes", "symbol": "arrow.counterclockwise"]
            top["commands"] = .object(commands)
            shown = .object(top)
        }
        XCTAssertEqual(try groups(shown), ["annotate", "page", "recipes", "primary"])
        XCTAssertEqual(try group("recipes", shown).map(\.name), ["start-over"])
        XCTAssertEqual(
            try bar(shown).filter { !["annotate", "page"].contains($0.toolbar) }.map(\.name), ["start-over", "command-palette"],
            "a bar that leaves a page's groups to a menu: the document's own, then the frame's")
        XCTAssertEqual(try bar(richTable).filter { !["annotate", "page"].contains($0.toolbar) }, [], "the document left: gone")
        // a row whose command the table does not hold is what the row says
        XCTAssertEqual(
            TableCommand.toolbar([["mine", "tools", "Mine", "Mine: do it", "hammer", false], ["bad"]], in: richTable),
            [TableCommand(name: "mine", title: "Mine", toolbar: "tools", symbol: "hammer")])

        let annotateGroup = try group("annotate", richTable)
        XCTAssertEqual(annotateGroup.map(\.menuTitle), ["Annotate a Passage…"])
        XCTAssertEqual(annotateGroup.first?.shortTitle, "Annotate")
        XCTAssertEqual(annotateGroup.first?.customID, "app.annotate")
        XCTAssertEqual(annotateGroup.first?.barShortcut, BarShortcut("m", modifiers: [.command, .shift]))
        XCTAssertEqual(
            annotateGroup.first?.toolbarShortcut, BarShortcut("m", modifiers: [.command, .shift]), "in no menu: the toolbar binds it")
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
        let last = try XCTUnwrap(BoundArg(json: command.last))
        guard case .value(let raw) = last else { return XCTFail("expected tagged .value argument") }
        let fields = try JSON.parse(raw)
        XCTAssertEqual(fields["ident"], ":person/born", "what the field holds")
        XCTAssertEqual(fields["kind"], "value", "else what it was drawn with")
        XCTAssertEqual(fields["many"], .bool(true), "a switch is true or false")
        XCTAssertNil(Gadget(["class": "push-button", "activate": ["x"]]).sending { _ in nil }, "a button with no form sends none")

        let submit = Gadget([
            "class": "push-button", "label": "Reply",
            "activate": ["reply", "review:1"],
            "submit": "form:reply:review:1/text",
        ])
        XCTAssertEqual(submit.sending { _ in nil }, ["reply", "review:1", .value("")])
        XCTAssertEqual(
            submit.sending { $0 == "form:reply:review:1/text" ? "=settled" : nil },
            ["reply", "review:1", .value("=settled")]
        )
    }

    func testGadgetIsCodeReflectsFieldKindHint() {
        XCTAssertTrue(Gadget(["class": "text-field", "code": true]).isCode)
        XCTAssertFalse(Gadget(["class": "text-area"]).isCode)
        XCTAssertFalse(Gadget(["class": "text-area", "code": false]).isCode)
    }
}

final class DropTests: XCTestCase {
    /// What a drop runs is the core's: the :drop translator for what is dragged and where
    /// it is let go, as the browser finds it.
    func testADropRunsWhatItsTranslatorSays() throws {
        let core = try Core()
        let table: JSON = [
            "root": "entity", "types": ["person": ["entity"], "place": ["entity"]],
            "commands": ["visit": ["doc": "Visit", "args": [["who", "person"], ["where", "place"]]]],
            "translators": [
                [
                    "id": 0, "from": "person", "onto": "place", "to": "command", "gesture": "drop", "priority": 0,
                    "command": ["visit", "object", "target"], "doc": "Visit",
                ]
            ],
        ]
        let grace: JSON = ["type": "person", "object": "grace", "title": "Grace Hopper"]
        let london: JSON = ["type": "place", "object": "london", "title": "London"]
        XCTAssertEqual(try core.dropHit(table: table, dragged: grace, onto: london)?["command"], ["visit", "object", "target"])
        XCTAssertNil(try core.dropHit(table: table, dragged: london, onto: grace), "nothing takes a place on a person")
        XCTAssertTrue(try core.dropTarget(table: table, london))
        XCTAssertFalse(try core.dropTarget(table: table, grace), "a drop is offered only where one is taken")
    }

    /// A presentation dragged carries itself, and is read back as itself.
    func testAPresentationDraggedIsCarriedAsItself() async throws {
        let p: JSON = ["type": "person", "object": "grace", "title": "Grace Hopper", "eid": 4]
        let data = Data(p.serialized.utf8)
        XCTAssertEqual(try JSON.parse(String(decoding: data, as: UTF8.self)), p)
        XCTAssertEqual(UTType.moldablePresentation.identifier, "co.fwoar.moldable.presentation")
    }
}

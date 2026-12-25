import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// What was HTML only, or the browser's own, and is now the port's (ticket 2240f78f): a
/// table that follows the order its document holds, rows edited in place, and a file
/// imported.
@MainActor
final class TableGridImportTests: XCTestCase {
    func session() async throws -> (Session, Writable) {
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let server = Writable(LocalTransport(core: try Fixtures.core(), documents: docs))
        let s = Session(transport: server, core: try Fixtures.core())
        await s.refreshListing()
        return (s, server)
    }

    /// The table of the own document that is given views and a `:sort` slot.
    func sorted(_ s: Session) throws -> JSON {
        try XCTUnwrap(s.tree?.root?.children.first { $0.tag == "table" && $0["order"] != nil })
    }

    func testATableFollowsTheOrderItsDocumentHolds() async throws {
        let (s, _) = try await session()
        await s.show("own")
        var table = try sorted(s)
        var order = try XCTUnwrap(TableOrder(table))
        // the slot empty: by its last column, a column of numbers from the largest
        XCTAssertEqual(order.column, 1)
        XCTAssertTrue(order.desc)
        XCTAssertEqual([order.shown, order.total], [2, 2])
        XCTAssertNil(order.line, "every row is shown: nothing to say under it")
        XCTAssertNil(order.more)
        XCTAssertEqual(table["rows"]?.array?.map { $0.array?[1] }, [1906, 1815])

        // a heading is the document's command: the slot holds the order, and the tree
        // made again has its rows in it — nothing is sorted here
        let ctx = PaneContext(session: s, manager: .standard())
        let head = try XCTUnwrap(order.head(1))
        XCTAssertEqual(head.activation, ["set-slot", "order", "=1 asc"])
        await s.run(try XCTUnwrap(head.activation))
        XCTAssertEqual(s.state["order"], "=1 asc")
        table = try sorted(s)
        order = try XCTUnwrap(TableOrder(table))
        XCTAssertFalse(order.desc)
        XCTAssertEqual(table["rows"]?.array?.map { $0.array?[1] }, [1815, 1906])
        XCTAssertEqual(order.head(1)?.activation, ["set-slot", "order", "=1 desc"], "again: the other way")
        XCTAssertEqual(order.head(0)?.activation, ["set-slot", "order", "=0 asc"])
        XCTAssertNil(order.head(2))

        // the other tables of the document hold no order: the port sorts what it has
        let plain = try XCTUnwrap(s.tree?.root?.children.first { $0.tag == "row" }?.children.first { $0.tag == "table" })
        XCTAssertNil(TableOrder(plain))

        // it draws, sorted by the document and by itself
        XCTAssertNotNil(ImageRenderer(content: TablePane(pane: table, ctx: ctx).frame(width: 500)).nsImage)
        XCTAssertNotNil(ImageRenderer(content: TablePane(pane: plain, ctx: ctx).frame(width: 500)).nsImage)
    }

    func testALongTableSaysHowMuchItShowsAndOffersMore() throws {
        // as the fixture `own-sorted` is drawn: "=1 desc 1"
        let tree = try XCTUnwrap(Fixtures.trees["own-sorted"])
        let table = try XCTUnwrap(tree["root"]?.children.first { $0.tag == "table" && $0["order"] != nil })
        let order = try XCTUnwrap(TableOrder(table))
        XCTAssertEqual(table["rows"]?.array?.count, 1, "no more rows than are shown")
        XCTAssertEqual(order.line, "showing 1 of 2 rows")
        XCTAssertEqual(order.more?.label, "more")
        XCTAssertEqual(order.more?.activation, ["set-slot", "order", "=1 desc 101"])
    }

    /// Ticket 856be89e: a table with views and no slot is the document's to draw too. Its
    /// pane holds the rows the web shows, says how they stand and offers nothing to change
    /// it; and a plain value that says its type is shown by a view of that type.
    func testATableWithViewsAndNoSlotStandsAsItIsDrawn() async throws {
        let (s, _) = try await session()
        await s.show("own")
        let table = try XCTUnwrap(s.tree?.root?.children.last { $0.tag == "table" && $0["order"] != nil })
        let order = try XCTUnwrap(TableOrder(table))
        XCTAssertFalse(order.sortable)
        XCTAssertNil(order.head(0))
        XCTAssertNil(order.head(1))
        XCTAssertNil(order.more)
        XCTAssertEqual(order.column, 1, "by its last column, as the web draws it")
        XCTAssertTrue(order.desc)
        XCTAssertEqual(table["rows"]?.array?.map { $0.array?[1]["text"] }, [1906, 1815])
        XCTAssertTrue(try XCTUnwrap(TableOrder(try sorted(s))).sortable)

        // the column of years: each a presentation of a year still, with its view's pane
        let year = try XCTUnwrap(table["rows"]?.array?.first?.array?[1])
        XCTAssertEqual(year["view"]?.string, "year-people")
        XCTAssertEqual(year["pane"]?.tag, "list")
        XCTAssertEqual(year["type"]?.string, "year")
        // and a list's values the same way
        let lists = s.tree?.root?.children.filter { $0.tag == "list" } ?? []
        let years = try XCTUnwrap(lists.first { $0["items"]?.array?.first?["view"]?.string == "year-people" })
        XCTAssertEqual(years["items"]?.array?.first?["pane"]?.tag, "list")

        let ctx = PaneContext(session: s, manager: .standard())
        XCTAssertNotNil(ImageRenderer(content: TablePane(pane: table, ctx: ctx).frame(width: 500)).nsImage)
    }

    func testATableWithNoOrderOfItsDocumentsSortsWhatItHas() {
        let ada: JSON = ["eid": 3, "type": "person", "title": "Ada", "object": "ada"]
        let rows: [JSON] = [["item 10", 2], [ada, 1], ["item 9", 3]]
        XCTAssertEqual(TableOrder.sorted(rows, by: nil), rows)
        let byName = TableOrder.sorted(rows, by: .init(column: 0, ascending: true))
        XCTAssertEqual(byName.map { TableOrder.text($0.array?[0]) }, ["Ada", "item 9", "item 10"], "an object by its title; 9 before 10")
        let byNumber = TableOrder.sorted(rows, by: .init(column: 1, ascending: false))
        XCTAssertEqual(byNumber.map { $0.array?[1] }, [3, 2, 1])
    }

    func testTheSortEffectIsNothingToDoAndSaysNothing() async throws {
        let (s, server) = try await session()
        await s.show("own")
        server.drawn = []
        await s.run(["sort-view", .value("0")])
        XCTAssertNil(s.notice, "no longer said to be not done")
        XCTAssertEqual(server.drawn, [])
    }

    func testAGridHoldsItsRowsAsWritten() async throws {
        let (s, _) = try await session()
        await s.show("own")
        let pane = try XCTUnwrap(s.tree?.root?.children.first { $0.tag == "grid" })
        XCTAssertNil(pane.html, "not an island")
        let gadget = Gadget(try XCTUnwrap(pane["gadget"]))
        XCTAssertEqual(gadget.kind, "grid")
        XCTAssertEqual(gadget.live, "rows/value")
        var grid = GridRows(gadget)
        XCTAssertEqual(grid.names, ["word", "year"])
        XCTAssertEqual(grid.rows, [["lace", "1815"], ["moth", ""]], "every row as wide as the columns")

        // unchanged, the core makes of them what the document wrote
        let said1 = await s.written(grid)
        XCTAssertEqual(said1, gadget.spec["value"]?.string)

        // a cell of a column of data is read; a row added and left empty is no row
        grid.set(1, 1, "{:about 1906}")
        grid.add()
        XCTAssertEqual(grid.rows.count, 3)
        let said2 = await s.written(grid)
        XCTAssertEqual(said2, #"[["lace" 1815] ["moth" {:about 1906}]]"#)
        grid.remove(0)
        grid.set(1, 0, "wing")
        let said3 = await s.written(grid)
        XCTAssertEqual(said3, #"[["moth" {:about 1906}] ["wing"]]"#)
        // what does not read as data is its text
        grid.set(0, 1, "{:about")
        let said4 = await s.written(grid)
        XCTAssertEqual(said4, #"[["moth" "{:about"] ["wing"]]"#)

        // the frame manager draws it by its gadget's class
        let ctx = PaneContext(session: s, manager: .standard())
        XCTAssertNotNil(ImageRenderer(content: ctx.draw(pane).frame(width: 400)).nsImage)
    }

    func testAFileIsKeptByTheServerAndItsMappingImported() async throws {
        let (s, server) = try await session()
        await s.show("own")
        // the gadget that takes a file: the bytes go to the server as they are, and its
        // command runs with the name they were kept under
        await s.keep(file: "people.csv", bytes: Data("name\nAda\n".utf8), then: ["set-slot", "word"])
        XCTAssertEqual(server.kept.first?.name, "/api/import-file?people.csv")
        XCTAssertEqual(server.kept.first?.bytes, Data("name\nAda\n".utf8))
        XCTAssertEqual(s.state["word"], "=people.csv")
        XCTAssertNil(s.notice)

        // the form's button: what the browser posts, and what the server says put in
        // the slot `imported`, the UI drawn again
        await s.show("import")
        server.answers = ["count": 2, "type": "person", "file": "people.csv"]
        server.drawn = []
        await s.run(["import-data", .value("people.csv"), .value(#"{"type":"person","id":"name","use:name":true}"#)])
        XCTAssertEqual(server.written.last?.path, "/api/import")
        XCTAssertEqual(
            server.written.last?.body,
            ["file": "people.csv", "form": ["type": "person", "id": "name", "use:name": true]])
        XCTAssertEqual(s.state["imported"], "=2 objects of type person from people.csv")
        XCTAssertEqual(server.drawn, ["import"])
        XCTAssertNil(s.notice)

        // a server that refuses: said where the count would be
        server.refuses = true
        await s.run(["import-data", .value("people.csv"), .value("{}")])
        XCTAssertEqual(s.state["imported"], "=not imported: no such attribute")
        // a document with no slot for it: said as a notice
        await s.show("own")
        await s.run(["import-data", .value("people.csv"), .value("{}")])
        XCTAssertEqual(s.notice, "not imported: no such attribute")
        await s.keep(file: "x.exe", bytes: Data(), then: ["set-slot", "word"])
        XCTAssertEqual(s.notice, "not kept: not a file to import")
    }

    func testTheImportPaneDrawsAFileChooserAndTheMappingAsAForm() async throws {
        let (s, _) = try await session()
        await s.show("own")
        let ctx = PaneContext(session: s, manager: .standard())
        // on a device nothing reads files: the core's pane says so
        let unsupported = try XCTUnwrap(s.tree?.root?.children.first { $0.tag == "import" })
        XCTAssertEqual(unsupported["unsupported"], true)
        XCTAssertNil(unsupported.html)
        XCTAssertNotNil(ImageRenderer(content: ctx.draw(unsupported).frame(width: 400)).nsImage)

        // as a server draws it for a file held: the chooser, and a form of gadgets
        let field: (String, String, String, JSON) -> JSON = { name, kind, label, value in
            [
                "class": .string(kind), "field": .string(name), "live": .string("form:import/" + name),
                "label": .string(label), "value": value,
            ]
        }
        let pane: JSON = [
            "tag": "import", "kind": "control", "slot": "file",
            "choose": ["class": "file-chooser", "label": "Another file…", "file": ["set-slot", "file"]],
            "file": "people.csv", "count": 2,
            "head": [field("type", "text-field", "each row is a", "person")],
            "columns": [
                [
                    "column": "born", "sample": "1815",
                    "fields": [field("use:born", "toggle-button", "keep", true), field("attr:born", "text-field", "attribute", "born")],
                ]
            ],
            "send": [
                "class": "push-button", "label": "Import", "activate": ["import-data", "people.csv"],
                "form": [
                    ["field": "type", "live": "form:import/type", "value": "person"],
                    ["field": "use:born", "live": "form:import/use:born", "value": true, "toggle": true],
                    ["field": "attr:born", "live": "form:import/attr:born", "value": "born"],
                ],
            ],
        ]
        XCTAssertNotNil(ImageRenderer(content: ctx.draw(pane).frame(width: 400)).nsImage)
        XCTAssertEqual(Gadget(pane["choose"]!).commandName, "set-slot", "a chooser is disabled with its command")
        // the button sends what the fields hold: as drawn, then as changed
        let send = Gadget(pane["send"]!)
        ctx.change(Gadget(pane["columns"]![0]!["fields"]![0]!), to: "false")
        ctx.change(Gadget(pane["head"]![0]!), to: "poet")
        let sent = try XCTUnwrap(send.sending { s.held($0) }?.array)
        XCTAssertEqual(sent.prefix(2), ["import-data", "people.csv"])
        let form = try JSON.parse(try XCTUnwrap(sent.last?["value"]?.string))
        XCTAssertEqual(form, ["type": "poet", "use:born": false, "attr:born": "born"])
    }

    func testAViewIsMoldedWhereItIsAndWhatIsShownDrawnAgain() async throws {
        let (s, server) = try await session()
        await s.show("own")
        // an inspector's view says the gadget that molds it: the designer, on this object
        let inspector = try XCTUnwrap(s.tree?.root?.children.first { $0.tag == "region" }?.children.first { $0.tag == "inspector" })
        let view = try XCTUnwrap(inspector["inspecting"]?["views"]?.array?.first)
        let design = Gadget(try XCTUnwrap(view["design"]))
        let tag = try XCTUnwrap(view["tag"]?.string)
        XCTAssertEqual(design.activation, ["design-view", .string("=" + tag), "=ada"])
        XCTAssertEqual(design.commandName, "design-view")

        // only a session that may design: the command says the operation it needs
        XCTAssertEqual(s.commandTable?["commands"]?["design-view"]?["ops"], ["design"])

        // run, nothing is drawn: the session says what to show over what is shown
        server.drawn = []
        let before = s.tree
        await s.run(try XCTUnwrap(design.activation))
        XCTAssertTrue(s.enabled("design-view"), "a table that names no operations forbids none")
        XCTAssertEqual(s.molding?.view, tag)
        XCTAssertEqual(s.molding?.object, "ada")
        XCTAssertEqual(s.molding?.address, "/ui/view:\(tag)?design=1&object=ada")
        XCTAssertEqual(server.drawn, [])
        XCTAssertEqual(s.tree, before)
        XCTAssertEqual(s.state["who"], "ada")
        // the designer closed: the same UI, in the same state, drawn again
        await s.molded()
        XCTAssertNil(s.molding)
        XCTAssertEqual(server.drawn, ["own"])
        XCTAssertEqual(s.state["who"], "ada")
        // a session whose token may read and no more: the command is disabled, so the
        // port offers no button for it and the core does not run it
        var table = try XCTUnwrap(s.commandTable?.object)
        table["ops"] = ["read"]
        XCTAssertTrue(try Fixtures.core().disabled(table: .object(table)).contains("design-view"))
        table["ops"] = ["read", "design"]
        XCTAssertFalse(try Fixtures.core().disabled(table: .object(table)).contains("design-view"))
        // it draws: the inspector with its button, and the sheet's modifier
        let ctx = PaneContext(session: s, manager: .standard())
        XCTAssertNotNil(ImageRenderer(content: ctx.draw(inspector).frame(width: 400)).nsImage)
        XCTAssertNotNil(ImageRenderer(content: Text("x").modifier(Molding(session: s))).nsImage)
    }
}

extension TableGridImportTests {
    /// A new view of the kind of thing an inspector shows, from the port (ticket
    /// 27b7c3fc): the web's "+ view", its address the core's to say.
    func testANewViewIsDesignedOnTheObjectShown() async throws {
        let (s, server) = try await session()
        await s.show("own")
        let inspector = try XCTUnwrap(s.tree?.root?.children.first { $0.tag == "region" }?.children.first { $0.tag == "inspector" })
        let new = Gadget(try XCTUnwrap(inspector["inspecting"]?["new-view"]))
        XCTAssertEqual(new.activation, ["new-view", "=person-view", "=ada", "=person"])
        server.drawn = []
        let before = s.tree
        await s.run(try XCTUnwrap(new.activation))
        XCTAssertEqual(
            s.molding,
            MoldedView(
                view: "person-view", object: "ada",
                address: "/ui/view:person-view?design=1&object=ada&presents=person&first=prompt"))
        XCTAssertEqual(s.tree, before, "what is shown is not left")
        // closed: the same UI drawn again, with whatever view was saved
        await s.molded()
        XCTAssertNil(s.molding)
        XCTAssertEqual(server.drawn, ["own"])
        // only for a session that may design
        var table = try XCTUnwrap(s.commandTable?.object)
        table["ops"] = ["read"]
        XCTAssertTrue(try Fixtures.core().disabled(table: .object(table)).contains("new-view"))
        table["ops"] = ["read", "design"]
        XCTAssertFalse(try Fixtures.core().disabled(table: .object(table)).contains("new-view"))
        // an object with no view of its own still has the way to make one
        let bare: JSON = [
            "tag": "inspector", "slot": "who",
            "inspecting": [
                "ref": "ada", "type": "person", "object": ["object": "ada", "type": "person"], "views": [],
                "new-view": try XCTUnwrap(inspector["inspecting"]?["new-view"]),
            ],
        ]
        let ctx = PaneContext(session: s, manager: .standard())
        XCTAssertNotNil(ImageRenderer(content: ctx.draw(bare).frame(width: 400)).nsImage)
    }
}

extension Session {
    /// A grid as it is written.
    fileprivate func written(_ grid: GridRows) async -> String? {
        let (columns, rows) = (grid.columns, grid.rows)
        return try? await room.ask { try $0.gridValue(columns: columns, rows: rows) }
    }
}

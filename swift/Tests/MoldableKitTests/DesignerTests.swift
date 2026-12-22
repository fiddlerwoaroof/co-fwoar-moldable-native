import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

#if os(macOS)
import AppKit
import SwiftUI
#endif

/// A server that answers a designer what the framework's own application did
/// (Fixtures/designer.json, written by co.fwoar.moldable-native.fixtures).
final class Designed: Transport, @unchecked Sendable {
    let inner: Transport
    let said: JSON
    var posts: [(path: String, body: JSON)] = []
    var refuses = false
    /// An older server's: its draft is HTML.
    var isOld = false
    /// The models the server says may be asked, where not the application's.
    var models: JSON?
    /// What the session may do, where not what the application's might.
    var session: JSON?

    init(_ inner: Transport) throws {
        self.inner = inner
        said = try Fixtures.json("designer")
    }

    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func panes(name: String, state: JSON) async throws -> PaneTree { try await inner.panes(name: name, state: state) }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }

    func read(_ path: String, _ query: [URLQueryItem]) async throws -> JSON {
        if path == "/api/models", let models { return models }
        if path == "/api/session", let session { return session }
        guard let answer = said["reads"]?[path] else { throw HTTPTransport.Refused(status: 404, message: "no such UI") }
        return answer
    }

    func write(_ path: String, _ body: JSON) async throws -> JSON {
        await Task.yield()
        if refuses { throw HTTPTransport.Refused(status: 503, message: "the server is away") }
        posts.append((path, body))
        if isOld { return ["source": "{}", "html": "<p>drawn</p>"] }
        let same = (said["posts"]?.array ?? []).filter { $0[0]?.string == path }
        // (a step back or forward is a text drawn before, with no command)
        let edits = body["commands"]?.array ?? []
        let drawn = edits.isEmpty ? same.first { $0[2]?["source"] == body["source"] } : same.first { $0[1]?.array == edits }
        return drawn?[2] ?? same.first?[2] ?? [:]
    }
}

/// The designer in a native port (ticket:6c6427bb): opened from its address, its commands
/// run by the session's one loop, what is typed given, saved.
@MainActor
final class DesignerTests: XCTestCase {
    func opened(_ address: String = "/ui/page?design=1") async throws -> (Designer, Designed, Session) {
        let server = try Designed(LocalTransport(core: try Fixtures.core(), documents: [:]))
        let session = Session(transport: server, core: try Fixtures.core())
        let designer = Designer(address, beside: session)
        await designer.open()
        return (designer, server, session)
    }

    private func field(_ designer: Designer, _ name: String) -> JSON? {
        designer.properties?["fields"]?.array?.first { $0["name"]?.string == name }
    }

    func testItOpensANodeIsSelectedAPropertySetUndoneAndSaved() async throws {
        let (designer, server, opener) = try await opened()
        XCTAssertNil(designer.failure)
        XCTAssertTrue(designer.isOpen)
        XCTAssertEqual(designer.title, "page")
        XCTAssertFalse(designer.isEdited)
        XCTAssertNil(designer.properties)
        XCTAssertEqual(server.posts.last?.body["form"], "panes")
        XCTAssertEqual(designer.session.tree?.root?.tag, "stack", "the copy is drawn")
        XCTAssertEqual(
            designer.session.toolbarCommands.map(\.name).filter(designer.enabled), ["design-ask", "designer-hide-properties"])

        await designer.run(["design-select", "0"])
        XCTAssertEqual(designer.selected, [0])
        XCTAssertEqual(designer.properties?["title"], "heading")
        let live = try XCTUnwrap(field(designer, "level")?["pane"]?["edits"]?.string)
        // typed: there is something to save, before it is given
        designer.session.setLive(live, "3")
        XCTAssertTrue(designer.isEdited)
        XCTAssertTrue(designer.enabled("designer-save"))
        XCTAssertEqual(server.posts.count, 1, "and nothing is asked of the server yet")
        // given twice (Return, and the field left): one edit
        async let first: Void = designer.give(live)
        async let second: Void = designer.give(live)
        _ = await (first, second)
        XCTAssertEqual(server.posts.count, 2)
        XCTAssertEqual(server.posts.last?.body["commands"], [["set-prop", [0], "level", 3]])
        XCTAssertEqual(field(designer, "level")?["pane"]?["value"], "3")
        XCTAssertNil(designer.session.held(live))
        XCTAssertTrue(designer.session.enabled("designer-undo"))

        await designer.run(["designer-undo"])
        XCTAssertFalse(designer.isEdited)
        XCTAssertEqual(field(designer, "level")?["pane"]?["value"], "2")
        XCTAssertFalse(designer.session.enabled("designer-undo"))
        await designer.run(["designer-redo"])
        XCTAssertTrue(designer.isEdited)

        let saved = await designer.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(designer.saves, 1)
        XCTAssertEqual(server.posts.last?.path, "/api/ui-save")
        XCTAssertNil(opener.mode, "the session it was opened from is in no mode")
    }

    /// What is typed belongs to the node it was typed for, though another is chosen at once.
    func testWhatIsTypedIsGivenBeforeAnotherNodeIsSelected() async throws {
        let (designer, server, _) = try await opened()
        await designer.run(["design-select", "0"])
        designer.session.setLive("property-level/value", "3")
        await designer.run(["design-select", ""])
        XCTAssertEqual(server.posts.last?.body["commands"], [["set-prop", [0], "level", 3]])
        XCTAssertEqual(designer.selected, [])
        XCTAssertEqual(designer.properties?["title"], "stack")
    }

    func testAServerThatDoesNotAnswerLosesNothing() async throws {
        let (designer, server, _) = try await opened()
        await designer.run(["design-select", "0"])
        server.refuses = true
        designer.session.setLive("property-level/value", "3")
        let saved = await designer.save()
        XCTAssertTrue(designer.complaint?.contains("the server is away") == true, designer.complaint ?? "nothing said")
        XCTAssertNotNil(designer.session.tree?.root)
        XCTAssertEqual(saved, true, "the value was refused: there is nothing of it in the copy")
    }

    /// A node dragged in the outline, and a component from the palette: let go, each runs the
    /// command the core says letting go there runs (the browser's designer's, design-edit),
    /// undone as any edit.
    func testWhatIsDraggedIsLetGoByTheBrowsersCommand() async throws {
        let (designer, server, _) = try await opened()
        let titles = { (designer.shown["outline"]?["gadget"]?["rows"]?[0]?["children"]?.array ?? []).map { $0["title"]?.text ?? "" } }
        XCTAssertTrue(designer.drops.isEmpty, "nothing is held")
        XCTAssertEqual(designer.shown["outline"]?["gadget"]?["rows"]?[0]?["children"]?[0]?["drag"], ["move": "0"])
        await designer.drag(["move": "0"])
        XCTAssertFalse(designer.drops.contains { $0["parent"] == "" && $0["index"] == 1 }, "where it is already is no place")
        let place = try XCTUnwrap(designer.drops.first { $0["parent"] == "" && $0["index"] == 2 })
        XCTAssertEqual(place["command"], ["design-edit", ["move-node", [0], [], 2]])
        await designer.drop(try XCTUnwrap(place["command"]))
        XCTAssertTrue(designer.drops.isEmpty, "let go: nothing is held")
        XCTAssertEqual(server.posts.last?.body["commands"], [["move-node", [0], [], 2]])
        XCTAssertEqual(titles().prefix(2), ["row", "heading"])
        XCTAssertTrue(designer.isEdited)
        await designer.run(["designer-undo"])
        XCTAssertEqual(titles().first, "heading")
        XCTAssertFalse(designer.isEdited)

        let library = designer.shown["palette"]?["library"]?["rows"]?.array ?? []
        XCTAssertEqual(library.first?["title"], "Container")
        let text = try XCTUnwrap(library.flatMap { $0["children"]?.array ?? [] }.first { $0["id"] == "text" })
        XCTAssertEqual(text["activate"], ["design-add", "text"])
        await designer.drag(try XCTUnwrap(text["drag"]))
        let top = try XCTUnwrap(designer.drops.first { $0["parent"] == "" && $0["index"] == 0 })
        await designer.drop(try XCTUnwrap(top["command"]))
        XCTAssertEqual(server.posts.last?.body["commands"], [["add-node", [], 0, "text"]])
        XCTAssertEqual(titles().first, "text")
    }

    /// What a pane's own button sends: its command with what its fields hold, as a gadget
    /// that says `accept` is activated.
    private func activate(_ designer: Designer, _ spec: JSON?) async throws {
        let gadget = Gadget(try XCTUnwrap(spec))
        let command = try XCTUnwrap(gadget.sending { designer.session.held($0) })
        await designer.session.run(command, acceptedAt: gadget.reads, clears: gadget.clears)
    }

    /// The sources, the state and the text: panes chosen by the tabs, each edited by the
    /// browser's designer's commands, named by the gadgets the core put in them.
    func testItsSourcesStateAndTextAreEditedByTheBrowsersCommands() async throws {
        let (designer, server, _) = try await opened()
        XCTAssertEqual(designer.pane, "node")
        let tabs = Gadget(designer.tabs)
        XCTAssertEqual((tabs.spec["options"]?.array ?? []).map { $0["text"]?.text ?? "" }, ["Component", "Sources", "State", "EDN"])
        await designer.run(try XCTUnwrap(tabs.changed(to: "sources")))
        XCTAssertEqual(designer.pane, "sources")

        // a source shown, its query changed: what is not typed is given as drawn
        await designer.run(try XCTUnwrap(Gadget(designer.sources["list"] ?? [:]).changed(to: "all")))
        XCTAssertEqual(designer.sources["shown"], "all")
        designer.session.setLive("design-source/query", "[:find ?e :where [?e :object/ident]]")
        try await activate(designer, designer.sources["apply"])
        XCTAssertEqual(server.posts.last?.body["commands"], [["set-source", "all", "[:find ?e :where [?e :object/ident]]", ""]])
        XCTAssertNil(designer.session.held("design-source/query"), "once applied, what was typed is let go of")
        XCTAssertTrue(designer.isEdited)

        // a slot added in the State pane
        await designer.run(try XCTUnwrap(tabs.changed(to: "state")))
        XCTAssertEqual((designer.state["slots"]?.array ?? []).map { $0["slot"]?.text ?? "" }, ["who"])
        designer.session.setLive("design-slot/new", "where")
        try await activate(designer, designer.state["add"]?["button"])
        XCTAssertEqual(server.posts.last?.body["commands"], [["set-slot", "where", ""]])

        // the text replaced; text that is no document is said, and changes nothing
        await designer.run(try XCTUnwrap(tabs.changed(to: "edn")))
        XCTAssertTrue(designer.text["gadget"]?["value"]?.text.contains(":ui/title") == true, "the working text, whole")
        designer.session.setLive("design-edn/document", "{:ui/title")
        try await activate(designer, designer.text["apply"])
        XCTAssertEqual(server.posts.last?.body["commands"], [["replace", "{:ui/title"]])
        XCTAssertTrue(designer.complaint?.contains("not readable") == true, designer.complaint ?? "nothing said")
        designer.session.setLive("design-edn/document", "{:ui/title \"Q\" :ui/layout [:stack [:text \"q\"]]}")
        try await activate(designer, designer.text["apply"])
        XCTAssertEqual(designer.session.tree?.title, "Q")
        XCTAssertEqual(designer.pane, "edn", "and the pane stays shown")
    }

    func testAnOlderServersDesignerIsShownElsewhere() async throws {
        let server = try Designed(LocalTransport(core: try Fixtures.core(), documents: [:]))
        server.isOld = true
        let designer = Designer("/ui/page?design=1", beside: Session(transport: server, core: try Fixtures.core()))
        await designer.open()
        XCTAssertTrue(designer.isElsewhere)
        let lost = Designer("/Some-page", beside: designer.session)
        await lost.open()
        XCTAssertNotNil(lost.failure)
    }
}

#if os(macOS)
/// The designer's window on the Mac: its parts, its closing, and how it looks.
@MainActor
final class DesignerWindowTests: XCTestCase {
    private func window(_ address: String = "/ui/page?design=1") async throws -> (DesignerWindow, Designed) {
        let server = try Designed(LocalTransport(core: try Fixtures.core(), documents: [:]))
        let designer = Designer(address, beside: Session(transport: server, core: try Fixtures.core()))
        let controller = DesignerWindow(designer, manager: .standard())
        await designer.open()
        await drawn()
        return (controller, server)
    }

    /// What follows the designer, drawn again (it is told on the next turn).
    private func drawn() async {
        for _ in 0..<5 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func snapshot(_ controller: DesignerWindow, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["MOLDABLE_SNAPSHOTS"] else { return }
        let window = try XCTUnwrap(controller.window)
        let frame = try XCTUnwrap(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()
        // (the row chosen as it is in a window in front: the material of one behind is not drawn here)
        let outline = controller.sidebar.outline.outlineView
        if outline.selectedRow >= 0 { outline.rowView(atRow: outline.selectedRow, makeIfNecessary: true)?.isEmphasized = true }
        let image = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: image)
        try XCTUnwrap(image.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    func testTheWindowIsADocumentsOwn() async throws {
        let (controller, _) = try await window()
        let window = try XCTUnwrap(controller.window)
        let outline = controller.sidebar.outline.outlineView
        XCTAssertEqual(window.title, "page")
        XCTAssertEqual(window.subtitle, "UI")
        XCTAssertFalse(window.isDocumentEdited)
        XCTAssertGreaterThan(outline.numberOfRows, 3, "the outline, opened")
        XCTAssertEqual(outline.selectedRow, -1)
        let bar = { window.toolbar?.items.map(\.itemIdentifier.rawValue).filter { $0.hasPrefix("designer-") } }
        XCTAssertEqual(bar(), ["designer-undo", "designer-redo", "designer-hide-properties", "designer-save"])
        try snapshot(controller, "designer")

        // a row chosen
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try await until { controller.designer.selected == [0] }
        await drawn()
        XCTAssertEqual(outline.selectedRow, 1)

        // a property set, and the Edit menu's Undo
        let undo = try XCTUnwrap(controller.windowWillReturnUndoManager(window))
        XCTAssertFalse(undo.canUndo)
        controller.designer.session.setLive("property-level/value", "3")
        await drawn()
        XCTAssertTrue(window.isDocumentEdited, "typed, and not yet given")
        await controller.designer.give("property-level/value")
        await drawn()
        XCTAssertTrue(window.isDocumentEdited)
        XCTAssertTrue(undo.canUndo)
        try snapshot(controller, "designer-edited")
        undo.undo()
        try await until { !controller.designer.isEdited }
        await drawn()
        XCTAssertFalse(window.isDocumentEdited)
        XCTAssertTrue(undo.canRedo)

        // the properties folded away
        await controller.designer.run(["designer-hide-properties"])
        await drawn()
        XCTAssertEqual(bar(), ["designer-undo", "designer-redo", "designer-show-properties", "designer-save"])
        XCTAssertTrue(controller.windowShouldClose(window), "nothing to lose")
    }

    /// A view with no object, and a stack with nothing in it: each a labelled box on the
    /// canvas, chosen by a click on it and outlined; in a view shown for itself, nothing.
    func testWhatDrawsNothingIsSeenAndSelectedOnTheCanvas() async throws {
        let (controller, _) = try await window()
        let designer = controller.designer
        let children = try XCTUnwrap(designer.session.tree?.root?.children)
        let view = try XCTUnwrap(children.first { $0.tag == "object-view" })
        XCTAssertEqual(view["placeholder"], ["label": "object-view: waits for who", "vacant": true])
        let path = try XCTUnwrap(view["path"])
        await designer.run(["design-select", .string(path.pathKey)])
        await drawn()
        XCTAssertEqual(designer.selected, path)
        XCTAssertEqual(designer.properties?["title"], "object-view")
        // (under a long list: brought into view)
        try await Task.sleep(for: .milliseconds(600))
        try snapshot(controller, "designer-empty-view")

        func size(_ pane: JSON, designed: Bool) throws -> CGSize {
            var ctx = PaneContext(session: designer.session, manager: .standard())
            ctx.saysPlaces = designed
            return NSHostingController(rootView: ctx.draw(pane)).sizeThatFits(in: CGSize(width: 300, height: 1000))
        }
        XCTAssertEqual(try size(view, designed: true), CGSize(width: 300, height: 28))
        XCTAssertEqual(try size(view, designed: false).height, 0)
        // one the core could not tell of: measured as it is drawn
        let unseen: JSON = [
            "tag": "stack", "kind": "container", "path": [9], "children": [], "placeholder": ["label": "x", "vacant": false],
        ]
        XCTAssertEqual(try size(unseen, designed: true).height, 28)
        XCTAssertEqual(try size(unseen, designed: false).height, 0)
        // and one that is drawn is as it was
        let text = try XCTUnwrap(children.first { $0.tag == "heading" })
        XCTAssertEqual(try size(text, designed: true), try size(text, designed: false))
    }

    /// The outline takes a drop only where the core says it may be let go; + shows the
    /// library, whose components are dragged from it.
    func testTheOutlineTakesADropWhereTheCoreSays() async throws {
        let (controller, _) = try await window()
        let gadget = controller.sidebar.outline
        let root = try XCTUnwrap(gadget.outlineView.item(atRow: 0))
        let heading = try XCTUnwrap(gadget.outlineView.item(atRow: 1))
        XCTAssertNil(gadget.place(onto: root, at: 2), "nothing is held")
        let writer = try XCTUnwrap(gadget.outlineView(gadget.outlineView, pasteboardWriterForItem: heading) as? NSPasteboardItem)
        XCTAssertEqual(writer.string(forType: .moldableHeld).flatMap { try? JSON.parse($0) }, ["move": "0"])
        XCTAssertNil(gadget.outlineView(gadget.outlineView, pasteboardWriterForItem: root), "the root is not taken hold of")

        await controller.designer.drag(["move": "0"])
        await drawn()
        XCTAssertEqual(gadget.place(onto: root, at: 2)?["command"], ["design-edit", ["move-node", [0], [], 2]])
        XCTAssertNil(gadget.place(onto: root, at: 1), "where it is already")
        XCTAssertNil(gadget.place(onto: heading, at: NSOutlineViewDropOnItemIndex), "a heading holds nothing")
        XCTAssertNil(gadget.place(onto: nil, at: 0), "beside the root")
        await controller.designer.dragEnded()
        await drawn()
        XCTAssertNil(gadget.place(onto: root, at: 2))

        let library = controller.sidebar.library.outlineView
        XCTAssertGreaterThan(library.numberOfRows, 2)
        XCTAssertEqual((library.item(atRow: 0) as? OutlineGadgetController.Row)?.title, "Container")
        let first = try XCTUnwrap(library.item(atRow: 1) as? OutlineGadgetController.Row)
        XCTAssertNotNil(first.drag?["add"])
        XCTAssertEqual(first.activate?[0], "design-add")
        if ProcessInfo.processInfo.environment["MOLDABLE_SNAPSHOTS"] != nil {
            let window = try XCTUnwrap(controller.window)
            window.setFrameOrigin(NSPoint(x: 100, y: 100))
            window.orderFront(nil)
            let plus = try XCTUnwrap(controller.sidebar.view.subviews.compactMap { $0 as? NSStackView }.first?.views.first)
            controller.sidebar.libraryPopover.show(relativeTo: plus.bounds, of: plus, preferredEdge: .maxY)
            await drawn()
            let content = try XCTUnwrap(controller.sidebar.library.view.window?.contentView)
            let image = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MOLDABLE_SNAPSHOTS"]!)
                    .appendingPathComponent("designer-library.png"))
            controller.sidebar.libraryPopover.close()
            window.orderOut(nil)
        }
    }

    /// The inspector's panes, chosen at its head: each drawn in the platform's controls.
    func testTheInspectorsPanesAreChosenAtItsHead() async throws {
        let (controller, _) = try await window()
        let designer = controller.designer
        for (pane, picture) in [("sources", "designer-sources"), ("state", "designer-state"), ("edn", "designer-edn")] {
            await designer.run(try XCTUnwrap(Gadget(designer.tabs).changed(to: pane)))
            if pane == "sources" { await designer.run(try XCTUnwrap(Gadget(designer.sources["list"] ?? [:]).changed(to: "all"))) }
            await drawn()
            XCTAssertEqual(designer.pane, pane)
            try snapshot(controller, picture)
        }
        await designer.run(["design-select", "0"])
        XCTAssertEqual(designer.pane, "node", "a node selected shows its properties")
    }

    /// Showing and hiding the properties is the View menu's, as an inspector's is, from the
    /// command table: the switch's state that applies, with the key a Mac app gives it.
    func testTheViewMenuHoldsTheCommandTables() async throws {
        let (controller, _) = try await window()
        let designer = controller.designer
        XCTAssertEqual(DesignerCommands.items(of: designer, in: "View").map(\.name), ["designer-hide-properties"])
        XCTAssertEqual(
            DesignerCommands.items(of: designer, in: "View").first?.shortcut, KeyboardShortcut("0", modifiers: [.command, .option]))
        await designer.run(["designer-hide-properties"])
        XCTAssertEqual(DesignerCommands.items(of: designer, in: "View").map(\.title), ["Show Properties"])
        XCTAssertTrue(DesignerCommands.items(of: designer, in: "Edit").isEmpty, "Undo and Redo are the Edit menu's own")
    }

    func testItAsksAsADocumentDoes() throws {
        XCTAssertEqual(DesignerWindow.question("page", canSave: true).buttons.map(\.title), ["Save", "Cancel", "Don’t Save"])
        XCTAssertEqual(DesignerWindow.question("page", canSave: false).buttons.map(\.title), ["Cancel", "Discard Changes"])
    }

    func testAClickIsOnTheInnermostNode() {
        let places: [JSON: CGRect] = [
            []: CGRect(x: 0, y: 0, width: 100, height: 100), [1]: CGRect(x: 0, y: 50, width: 100, height: 50),
            [1, 0]: CGRect(x: 0, y: 50, width: 50, height: 50),
        ]
        XCTAssertEqual(DrawnPlaces.node(at: CGPoint(x: 10, y: 60), among: places), [1, 0])
        XCTAssertEqual(DrawnPlaces.node(at: CGPoint(x: 90, y: 60), among: places), [1])
        XCTAssertEqual(DrawnPlaces.node(at: CGPoint(x: 90, y: 10), among: places), [])
        XCTAssertNil(DrawnPlaces.node(at: CGPoint(x: 200, y: 10), among: places))
        XCTAssertEqual(([1, 0] as JSON).pathKey, "1,0")
    }

    private func until(_ holds: () -> Bool) async throws {
        for _ in 0..<200 where !holds() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(holds())
    }
}
#endif

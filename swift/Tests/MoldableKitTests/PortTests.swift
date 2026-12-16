import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// The SwiftUI port over the fixtures: a session whose trees the core makes on
/// the device (LocalTransport), so the whole loop runs without a server.
@MainActor
final class PortTests: XCTestCase {
    func session() async throws -> Session {
        let core = try Fixtures.core()
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let s = Session(transport: LocalTransport(core: core, documents: docs), core: try Fixtures.core())
        await s.refreshListing()
        return s
    }

    /// Every pane the framework draws natively (it carries no HTML) has a concrete view here.
    func testTheFrameManagerDrawsEveryNativePane() throws {
        let manager = FrameManager.standard()
        var seen = Set<String>()
        func walk(_ p: JSON) {
            // (a behaviour draws nothing whatever it carries: what provides live data
            // says its name in its pane, and the session answers for it — Session+Live)
            if p.html == nil, p.kind != "behaviour" { seen.insert(p.tag) }
            p.children.forEach(walk)
            (p["inspecting"]?["views"]?.array ?? []).compactMap { $0["pane"] }.forEach(walk)
            for q in p["panes"]?.array ?? [] { (q["views"]?.array ?? []).compactMap { $0["pane"] }.forEach(walk) }
        }
        for (_, tree) in try Fixtures.trees.object ?? [:] { if let root = tree["root"] { walk(root) } }
        XCTAssertTrue(seen.isSuperset(of: ["stack", "row", "table", "list", "inspector", "columns", "input", "choose"]))
        for tag in seen { XCTAssertTrue(manager.draws(tag), "no concrete pane for \(tag)") }
    }

    /// A tap runs what the browser's click runs, and the tree is made again in the new state.
    func testATapRunsTheTranslatorAndRedraws() async throws {
        let s = try await session()
        XCTAssertTrue(s.uis.contains { $0.name == "own" })
        await s.show("own")
        XCTAssertEqual(s.state["who"], "ada")
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]
        let said1 = await s.answered(for: grace)
        XCTAssertEqual(said1.hit("select")?["doc"]?.string, "Show whom they know")
        await s.gesture("select", on: grace)
        XCTAssertEqual(s.state["who"], "grace")
        XCTAssertNil(s.notice)
        // the inspector follows the slot: the tree was made again
        let inspector = s.tree?.root?.children.first { $0.tag == "region" }?.children.first { $0.tag == "inspector" }
        XCTAssertEqual(inspector?["inspecting"]?["ref"], "grace")
        // a gadget: a ✕ empties the slot
        await s.run(["clear-slot", "who"])
        XCTAssertEqual(s.state["who"], .null)
        // a command lacking a value asks for all its arguments in a sheet — no view
        // accepts it, so the one its signature makes: a field each — holding what it
        // has, and runs once it is accepted
        await s.run(["set-slot", "word"])
        XCTAssertEqual(s.asking?.fields.map(\.arg), ["slot", "value"])
        XCTAssertEqual(s.asking?.reads, ["slot": "arg-0/value", "value": "arg-1/value"])
        XCTAssertEqual(s.asking?.tree?.root?.children.map(\.tag), ["field", "field"])
        XCTAssertEqual(s.live["arg-0/value"], "word")
        XCTAssertNil(s.accepting)
        s.setLive("arg-1/value", "engine")
        await s.acceptSheet()
        XCTAssertNil(s.asking)
        XCTAssertNil(s.wanted)
        XCTAssertEqual(s.state["word"], "=engine")
        // given up, it runs nothing
        await s.run(["set-slot", "word"])
        s.cancelSheet()
        XCTAssertNil(s.asking)
        XCTAssertEqual(s.state["word"], "=engine")
    }

    /// A menu that remembers begins on the choice last accepted in it, where that is still
    /// offered; one given up keeps nothing.
    func testAMenuThatRemembersBeginsOnTheChoiceLastAccepted() async throws {
        let suite = "moldable.tests.\(UUID().uuidString)"
        Remembered.store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            Remembered.store.removePersistentDomain(forName: suite)
            Remembered.store = .standard
        }
        func options(_ x: JSON) -> [String] {
            if x["gadget"]?["live"]?.string == "year-menu/value" {
                return (x["gadget"]?["options"]?.array ?? []).compactMap { $0["value"]?.string }
            }
            return ((x.array ?? []) + (x.object.map { Array($0.values) } ?? [])).flatMap(options)
        }
        let s = try await session()
        await s.show("own")
        await s.run(["note", .value("lace")])
        let years = options(try XCTUnwrap(s.asking?.tree?.root))
        let first = try XCTUnwrap(s.live["year-menu/value"])
        XCTAssertEqual(first, years.first, "nothing kept yet: the first row")
        let other = try XCTUnwrap(years.last)
        XCTAssertNotEqual(other, first)
        // chosen and given up: nothing is kept
        s.setLive("year-menu/value", other)
        s.cancelSheet()
        await s.run(["note", .value("lace")])
        XCTAssertEqual(s.live["year-menu/value"], first)
        // chosen and accepted: the next sheet begins on it
        s.setLive("year-menu/value", other)
        await s.acceptSheet()
        XCTAssertEqual(Remembered.all, ["note-year": other])
        await s.run(["note", .value("lace")])
        XCTAssertEqual(s.live["year-menu/value"], other)
        // what is kept but no longer offered is not chosen
        s.cancelSheet()
        Remembered.keep("note-year", "no such year")
        await s.run(["note", .value("lace")])
        XCTAssertEqual(s.live["year-menu/value"], first)
    }

    /// The view that :accepts a command is its sheet: its gadgets hold what they are
    /// given and what is typed or chosen, and accepting reads them as the arguments.
    func testTheViewThatAcceptsACommandIsItsSheet() async throws {
        let s = try await session()
        await s.show("own")
        await s.run(["note", .value("lace")])
        let asking = try XCTUnwrap(s.asking)
        XCTAssertEqual(asking.title, "Note")
        XCTAssertEqual(asking.doc, "Note a word and a year")
        XCTAssertEqual(asking.reads, ["word": "word-field/value", "year": "year-menu/value"])
        XCTAssertNotNil(asking.tree?.root)
        // the field begins with the word the command had, bare; the menu with its first row
        XCTAssertEqual(s.live["word-field/value"], "lace")
        let year = try XCTUnwrap(s.live["year-menu/value"])
        XCTAssertFalse(year.isEmpty)
        // a gadget that holds its value keeps what is typed in the session, runs nothing
        let field = Gadget(["class": "text-field", "live": "word-field/value"])
        XCTAssertNil(field.changed(to: "x"))
        // any typed gadget tags its text (even without `plain`), keeping a leading '='
        let searchGadget = Gadget(["class": "text-field", "value-changed": ["search"]])
        XCTAssertEqual(searchGadget.changed(to: "=foo"), ["search", .value("=foo")])
        let menuGadget = Gadget(["class": "option-pane", "value-changed": ["set-slot", "word"]])
        XCTAssertEqual(menuGadget.changed(to: "=egg"), ["set-slot", "word", .string("=egg")])
        // a menu of more than a menu holds is a field that accepts only what it offers:
        // what it gives is a choice, as a menu's is
        let longMenu = Gadget(["class": "text-field", "strict": true, "value-changed": ["set-slot", "who"]])
        XCTAssertEqual(longMenu.changed(to: "person:7"), ["set-slot", "who", .string("person:7")])
        s.setLive("word-field/value", "engine")
        await s.acceptSheet()
        XCTAssertNil(s.asking)
        XCTAssertEqual(s.state["word"], "=engine")
        XCTAssertEqual(s.state["where"], .string("=" + year))
    }

    /// The heading being read is the last one scrolled up to the top, else the first; a
    /// new tree starts again.
    func testTheHeadingBeingReadFollowsTheScroll() async throws {
        let s = try await session()
        await s.show("own")
        XCTAssertNil(s.reading)
        s.heading("one", isAt: 20)
        s.heading("two", isAt: 400)
        s.heading("three", isAt: 900)
        XCTAssertEqual(s.reading, "one")
        s.heading("one", isAt: -500)
        s.heading("two", isAt: -40)
        s.heading("three", isAt: 460)
        XCTAssertEqual(s.reading, "two")
        s.heading("one", isAt: 300)
        s.heading("two", isAt: 700)
        s.heading("three", isAt: 1200)
        XCTAssertEqual(s.reading, "one", "above the first: the first")
        await s.run(["clear-slot", "who"])
        XCTAssertEqual(s.reading, "one", "a redraw of the same UI keeps it")
        await s.show("own", state: ["who": "grace"])
        XCTAssertNil(s.reading, "shown again: its headings say where they are")
    }

    /// A command that says what to confirm asks it before anything is done.
    func testACommandAsksWhatItConfirms() async throws {
        let s = try await session()
        await s.show("own")
        XCTAssertEqual(s.state["who"], "ada")
        await s.run(["forget"])
        XCTAssertEqual(s.confirming?.question, "Forget whom they know?")
        XCTAssertEqual(s.state["who"], "ada")
        s.cancelConfirming()
        XCTAssertNil(s.confirming)
        XCTAssertEqual(s.state["who"], "ada")
        await s.run(["forget"])
        await s.confirm()
        XCTAssertNil(s.confirming)
        XCTAssertEqual(s.state["who"], .null)
    }

    /// A command lacking an object: it is pointed at. While it is wanted, a gesture on
    /// a presentation of its type answers it — and runs no command of its own — and the
    /// menu and the pointer's line say what answers.
    func testAnObjectWantedIsPointedAt() async throws {
        let s = try await session()
        await s.show("own")
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]
        let london: JSON = ["eid": 5, "type": "place", "title": "London", "object": "london", "ns": "place"]
        await s.run(["pick"])
        XCTAssertEqual(s.accepting, "person")
        XCTAssertTrue(s.wanted?.prompt.contains("point at a person") ?? false, s.wanted?.prompt ?? "")
        let hit1 = await s.hit("select", on: london)
        XCTAssertNil(hit1, "another type is not sensitive")
        let said2 = await s.answered(for: grace)
        XCTAssertNotNil(said2.line)
        let said3 = await s.answered(for: grace)
        XCTAssertFalse(said3.menu.isEmpty)
        await s.gesture("select", on: london)
        XCTAssertEqual(s.accepting, "person", "a click on what does not answer does nothing")
        await s.gesture("select", on: grace)
        XCTAssertNil(s.wanted)
        XCTAssertEqual(s.state["who"], "grace")
    }

    /// An object wanted can be named instead of pointed at: a sheet of the one field its
    /// type has. Cancelled or left empty it is still pointed at; accepted, what it holds
    /// answers the argument and the command runs.
    func testAnObjectWantedIsNamedInASheet() async throws {
        let s = try await session()
        await s.show("own")
        await s.run(["clear-slot", "who"])
        await s.run(["pick"])
        XCTAssertEqual(s.accepting, "person")
        XCTAssertTrue(s.canNameWanted)
        await s.nameWanted()
        let asking = try XCTUnwrap(s.asking)
        XCTAssertEqual(asking.fields.map(\.arg), ["who"])
        XCTAssertEqual(asking.reads, ["who": "arg-0/value"])
        XCTAssertEqual(asking.title, "Show whom they know: who")
        let field = try XCTUnwrap(asking.tree?.root?.children.first?["gadget"])
        XCTAssertEqual(field["strict"], true, "no view accepts a person here: the field that completes")
        XCTAssertFalse(s.canNameWanted, "one sheet at a time")
        s.cancelSheet()
        XCTAssertEqual(s.accepting, "person", "cancelled: still to be pointed at")
        await s.nameWanted()
        await s.acceptSheet()
        XCTAssertNil(s.asking)
        XCTAssertEqual(s.accepting, "person", "left empty: still to be pointed at")
        await s.nameWanted()
        s.setLive("arg-0/value", "grace")
        await s.acceptSheet()
        XCTAssertNil(s.asking)
        XCTAssertNil(s.wanted)
        XCTAssertEqual(s.state["who"], "grace")
    }

    /// A document's parts are presentations: what a gesture on each does is the table's
    /// (the framework's own translators), and the effects are done here.
    func testADocumentsPartsAreDoneWithByTheirTranslators() async throws {
        let s = try await session()
        await s.show("own")
        let heading: JSON = ["type": "heading", "object": "works", "value": true, "prose": true, "title": "Works"]
        let code: JSON = ["type": "code-block", "object": "(+ 1 2)", "value": true, "prose": true, "title": "clojure code"]
        let link: JSON = ["type": "link", "object": "https://example.org", "value": true, "title": "a site"]
        // a heading: nothing on a click (it is read and selected, never moved), a link to
        // its place in the menu
        let hit2 = await s.hit("select", on: heading)
        XCTAssertNil(hit2)
        let said4 = await s.answered(for: heading)
        XCTAssertEqual(said4.menu.map { $0["command"]?[0]?.string }, ["copy-link"])
        // code: nothing on a click (its text stays selectable), copying in the menu
        let hit3 = await s.hit("select", on: code)
        XCTAssertNil(hit3)
        let said5 = await s.answered(for: code)
        XCTAssertEqual(said5.menu.map { $0["command"]?[0]?.string }, ["copy-text"])
        // a link out: opened by select, its address copied from the menu
        let hit4 = await s.hit("select", on: link)
        XCTAssertEqual(hit4?["command"], ["open-link", "object"])
        let said6 = await s.answered(for: link)
        XCTAssertTrue(said6.menu.contains { $0["command"]?[0]?.string == "copy-text" })
        // as an address inside a run of text, it comes back whole
        let url = try XCTUnwrap(PresentationLink.url(for: link))
        XCTAssertEqual(PresentationLink.presentation(in: url), link)
    }

    /// The pointer's line and the menu are in this platform's words.
    func testTheGesturesAreSaidInThePlatformsWords() async throws {
        let s = try await session()
        await s.show("own")
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]
        s.gestureWords = ["select": "tap", "menu": "long press"]
        let said7 = await s.answered(for: grace)
        XCTAssertEqual(said7.line, "person  ·  tap: Show whom they know  ·  long press: menu")
        let said8 = await s.answered(for: grace)
        XCTAssertEqual(said8.menu.first?["gesture"], "tap")
    }

    /// The test document drawn, written as a PNG where $MOLDABLE_SNAPSHOTS names a
    /// directory (for a person to look at; nothing is compared).
    func testDrawsTheOwnDocument() async throws {
        let s = try await session()
        // a window's width, and a phone's: the panes adapt to their box, so a narrow box
        // here draws what a phone draws
        for (width, name) in [(900.0, "own"), (390.0, "own-phone")] {
            await s.show("own", state: ["path": "ada|london"])
            // (an image renderer draws nothing inside a scroll view: the content itself)
            let view = MoldableContent(session: s).frame(width: width).background(.white).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.nsImage, "the view draws")
            XCTAssertGreaterThan(image.size.height, 300)
            if let dir = ProcessInfo.processInfo.environment["MOLDABLE_SNAPSHOTS"],
                let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
        }
    }
}

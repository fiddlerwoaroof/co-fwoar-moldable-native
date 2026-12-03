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
            if p.html == nil { seen.insert(p.tag) }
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
        XCTAssertEqual(s.pointerDoc("select", on: grace), "Show whom they know")
        await s.gesture("select", on: grace)
        XCTAssertEqual(s.state["who"], "grace")
        XCTAssertNil(s.notice)
        // the inspector follows the slot: the tree was made again
        let inspector = s.tree?.root?.children.last?.children.first { $0.tag == "inspector" }
        XCTAssertEqual(inspector?["inspecting"]?["ref"], "grace")
        // a gadget: a ✕ empties the slot
        await s.run(["clear-slot", "who"])
        XCTAssertEqual(s.state["who"], .null)
        // a command lacking a value asks for it in a sheet, and runs once it is given
        await s.run(["set-slot", "word"])
        XCTAssertEqual(s.asking?.arg, "value")
        XCTAssertNil(s.accepting)
        await s.answer(value: "engine")
        XCTAssertNil(s.wanted)
        XCTAssertEqual(s.state["word"], "=engine")
        // given up, it runs nothing
        await s.run(["set-slot", "word"])
        s.cancelWanted()
        XCTAssertNil(s.wanted)
        XCTAssertEqual(s.state["word"], "=engine")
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
        XCTAssertNil(s.hit("select", on: london), "another type is not sensitive")
        XCTAssertNotNil(s.pointerLine(on: grace))
        XCTAssertFalse(s.menu(for: grace).isEmpty)
        await s.gesture("select", on: london)
        XCTAssertEqual(s.accepting, "person", "a click on what does not answer does nothing")
        await s.gesture("select", on: grace)
        XCTAssertNil(s.wanted)
        XCTAssertEqual(s.state["who"], "grace")
    }

    /// A document's parts are presentations: what a gesture on each does is the table's
    /// (the framework's own translators), and the effects are done here.
    func testADocumentsPartsAreDoneWithByTheirTranslators() async throws {
        let s = try await session()
        await s.show("own")
        let heading: JSON = ["type": "heading", "object": "works", "value": true, "title": "Works"]
        let code: JSON = ["type": "code-block", "object": "(+ 1 2)", "value": true, "title": "clojure code"]
        let link: JSON = ["type": "link", "object": "https://example.org", "value": true, "title": "a site"]
        // a heading: select goes to it
        XCTAssertEqual(s.hit("select", on: heading)?["command"], ["scroll-to", "object"])
        let before = s.pointings
        await s.gesture("select", on: heading)
        XCTAssertEqual(s.fragment, "works")
        XCTAssertEqual(s.pointings, before + 1)
        XCTAssertNil(s.notice)
        // code: nothing on a click (its text stays selectable), copying in the menu
        XCTAssertNil(s.hit("select", on: code))
        XCTAssertEqual(s.menu(for: code).map { $0["command"]?[0]?.string }, ["copy-text"])
        // a link out: opened by select, its address copied from the menu
        XCTAssertEqual(s.hit("select", on: link)?["command"], ["open-link", "object"])
        XCTAssertTrue(s.menu(for: link).contains { $0["command"]?[0]?.string == "copy-text" })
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
        XCTAssertEqual(s.pointerLine(on: grace), "person  ·  tap: Show whom they know  ·  long press: menu")
        XCTAssertEqual(s.menu(for: grace).first?["gesture"], "tap")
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

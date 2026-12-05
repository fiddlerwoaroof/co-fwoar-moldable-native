import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// The :markdown pane drawn natively, and addresses followed through a route table.
@MainActor
final class MarkdownTests: XCTestCase {
    func session() async throws -> Session {
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let s = Session(transport: LocalTransport(core: try Fixtures.core(), documents: docs), core: try Fixtures.core())
        await s.refreshListing()
        return s
    }

    /// A document as co.fwoar.moldable.markdown-data makes one (the framework's test
    /// checks the Clojure side makes this shape).
    static let doc: JSON = [
        "doc", ["finish": ["footnotes"], "footnotes": ["1": [["p", [:], "in 1843"]]], "order": ["1"]],
        ["h", ["level": 1, "id": "ada"], "Ada Lovelace"],
        [
            "p", [:], "She ", ["em", [:], "wrote"], " the ", ["strong", [:], "notes"], " on the ",
            ["a", ["href": "https://example.org"], "engine"], ", with ", ["code", [:], "Note G"], ".", ["fnref", ["id": "1"]],
            ["softbreak", [:]], "A link: ", ["wikilink", ["ref": "babbage", "label": "Babbage", "href": "/babbage", "missing": false]], ".",
        ],
        ["h", ["level": 2, "id": "works"], "Works"],
        [
            "ul", ["tight": true], ["li", [:], ["p", [:], ["task", ["checked": true]], " the notes"]],
            ["li", [:], ["p", [:], "the letters"]],
        ],
        [
            "table", ["align": ["left", "right"]],
            ["thead", [:], ["tr", [:], ["th", ["align": "left"], "work"], ["th", ["align": "right"], "year"]]],
            ["tbody", [:], ["tr", [:], ["td", ["align": "left"], "Notes"], ["td", ["align": "right"], "1843"]]],
        ],
        ["blockquote", [:], ["p", [:], "That brain of mine is something more than merely mortal."]],
        ["pre", ["info": "clojure"], "(+ 1 2)\n"],
        ["island", ["html": "<p>a query's result</p>"]],
    ]

    func testADocumentIsDrawnNatively() async throws {
        let s = try await session()
        let manager = FrameManager.standard()
        XCTAssertTrue(manager.draws("markdown"))
        let ctx = PaneContext(session: s, manager: manager)
        let pane: JSON = ["tag": "markdown", "kind": "control", "object": "ada", "doc": MarkdownTests.doc]
        XCTAssertNil(pane.html, "a document is not an island")

        let mctx = MarkdownContext(pane: ctx, extensions: manager.markdown, notes: ["1": 1])
        let para = MarkdownTests.doc.markdownChildren[1].markdownChildren
        let text = String(mctx.inline(para).characters)
        XCTAssertEqual(
            text, "She wrote the notes on the engine, with Note G.1 A link: Babbage.",
            "an application's node it does not know is drawn by its label")
        XCTAssertTrue(mctx.isBlock(["island", ["html": "x"]]), "a node carrying html is a block: an island")

        // an application draws its own nodes
        manager.markdown.inline("wikilink") { node, _ in
            var a = AttributedString("→" + (node.markdownAttrs["label"]?.string ?? ""))
            a.link = URL(string: node.markdownAttrs["href"]?.string ?? "")
            return a
        }
        let link: JSON = ["wikilink", ["label": "Babbage", "href": "/babbage"]]
        let drawn = mctx.inline(link)
        XCTAssertEqual(String(drawn.characters), "→Babbage")
        XCTAssertEqual(drawn.runs.first?.link?.relativeString, "/babbage")

        for (width, name) in [(720.0, "markdown"), (390.0, "markdown-phone")] {
            let view = manager.view(for: pane, in: ctx).padding().frame(width: width).background(.white).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.nsImage)
            XCTAssertGreaterThan(image.size.height, 300)
            if let dir = ProcessInfo.processInfo.environment["MOLDABLE_SNAPSHOTS"],
                let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
        }
    }

    func testAnAddressGoesThroughTheRouteTable() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/" "show-home"] ["/ui/{name*}" "show-ui"] ["/{page*}" "show-page"]]}]}
            """
        var shown: [String] = []
        s.handle("show-page") { _, arg in
            shown.append(arg?.string ?? "?"); return true
        }

        await s.follow("/ui/browse")
        XCTAssertEqual(s.name, "browse", "show-ui is the session's own effect")
        await s.follow("/babbage#works")
        XCTAssertEqual(shown, ["babbage"], "show-page is the application's")
        XCTAssertEqual(s.fragment, "works", "the fragment is pointed at")
        await s.follow("/wp:Ada_Lovelace")
        XCTAssertEqual(shown.last, "wp:Ada_Lovelace")
        let outside = await s.follow("https://example.org/x")
        XCTAssertFalse(outside, "an address outside the application is the host's to open")
    }

    /// A page that is slow to come (over Iroh, say), overtaken by the next one followed,
    /// does not write its address when it ends: the address stays what is shown (it sent
    /// a phone from the sidebar back to the page, and the sidebar marked the wrong row).
    func testAnAddressOvertakenDoesNotWriteItsAddress() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        var release: CheckedContinuation<Void, Never>?
        s.handle("show-page") { _, arg in
            if arg?.string == "slow" { await withCheckedContinuation { release = $0 } }
            return true
        }
        let slow = Task { await s.follow("/slow") }
        while release == nil { await Task.yield() }
        await s.follow("/fast")
        XCTAssertEqual(s.address, "/fast")
        release?.resume()
        _ = await slow.value
        XCTAssertEqual(s.address, "/fast", "the slow one, overtaken, leaves the address alone")
        await s.goBack()
        XCTAssertEqual(s.address, "/fast", "and is no place to go back to: it was never shown")
    }

    /// What a phone shows follows one thing: a navigation beginning. Following, back and
    /// forward each count one; a redraw (after a write, a retry, a background load) does
    /// not, so it never takes the reader off the sidebar.
    func testOnlyANavigationCountsAsOne() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        s.handle("show-page") { _, _ in true }
        let start = s.navigation
        await s.redraw()
        XCTAssertEqual(s.navigation, start, "a redraw is no navigation")
        await s.follow("/a")
        XCTAssertEqual(s.navigation, start + 1)
        await s.follow("/b")
        await s.goBack()
        await s.goForward()
        XCTAssertEqual(s.navigation, start + 4)
        await s.redraw()
        XCTAssertEqual(s.navigation, start + 4)
        await s.follow("#a-place")
        XCTAssertEqual(s.navigation, start + 4, "pointing at a place on the page is no navigation")
    }

    /// An effect may say where what it showed really is (a note's address is its
    /// page's): the address followed becomes that one, with no step of its own in the
    /// history; and a fragment is pointed at decoded.
    func testAnEffectReplacesTheAddressFollowed() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        s.handle("show-page") { s, arg in
            let ref = arg?.string ?? ""
            if ref.hasPrefix("ann:") { s.shown(at: "/noted#" + ref) }
            return true
        }
        await s.follow("/a")
        await s.follow("/ann:x")
        XCTAssertEqual(s.address, "/noted#ann:x")
        XCTAssertEqual(s.backList, ["/a"], "the note's own address is no step back")
        XCTAssertEqual(s.fragment, "ann:x")
        await s.follow("/b#ann%3Ay")
        XCTAssertEqual(s.address, "/b#ann%3Ay", "kept as written")
        XCTAssertEqual(s.fragment, "ann:y", "pointed at decoded")
        await s.follow("/c")
        XCTAssertEqual(s.address, "/c", "a replacement holds for its own navigation only")
    }

    /// What is shown with no address of its own leaves nothing of the UI before it to be
    /// redrawn or acted on; a command with no route that shows something is a step in the
    /// history all the same; and a UI's state travels in its address, read back when the
    /// address is followed.
    func testWhatIsShownWithoutARouteIsAStepAndAUIsStateIsInItsAddress() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/ui/{name}" "show-ui"] ["/{page*}" "show-page"]]}]}
            """
        s.handle("show-page") { _, _ in true }
        var queried: [String: String] = [:]
        s.handle("show-ui") { s, _ in
            queried = s.query; return true
        }
        await s.follow("/a")
        // (the frame's table, which a presented tree inherits in the app, is the shown UI's here)
        s.present(PaneTree(["title": "Made", "root": ["tag": "made", "kind": "control"], "table": s.tree?.table ?? [:]]))
        XCTAssertNil(s.name, "no UI by name is shown")
        XCTAssertEqual(s.state, [:])
        s.shown(at: nil)
        XCTAssertNil(s.address, "an answer coming in has no address")
        XCTAssertEqual(s.backList, ["/a"], "but back is where it was asked")
        await s.goBack()
        XCTAssertEqual(s.address, "/a")
        s.shown(at: Session.address(ui: "inspect", state: ["path": "a b"]))
        XCTAssertEqual(s.address, "/ui/inspect?path=a%20b")
        XCTAssertEqual(s.backList, ["/a"])
        await s.goBack()
        await s.goForward()
        XCTAssertEqual(queried, ["path": "a b"], "the state read back from the address")
        XCTAssertEqual(s.address, "/ui/inspect?path=a%20b")
        XCTAssertEqual(s.query, [:], "the query is the navigation's only")
        await s.follow("/ui/browse?entity=x#here")
        XCTAssertEqual(s.address, "/ui/browse?entity=x#here", "a followed address keeps its query")
        XCTAssertEqual(queried, ["entity": "x"])
    }

    /// Open in New Window: where the application can open windows, a window at the
    /// object's address; where it cannot (a phone), the address followed here.
    func testOpenInANewWindowOpensOneWhereThereAreWindows() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        var shown: [String] = []
        s.handle("show-page") { _, arg in
            shown.append(arg?.string ?? "?"); return true
        }
        var windows: [String] = []
        s.openWindow = { windows.append($0) }
        let babbage: JSON = ["type": "person", "object": "babbage", "title": "Charles Babbage"]
        XCTAssertNotNil(s.commandTable?["commands"]?["open-window"], "the framework's command")
        await s.choose(["command": ["open-window", "object"]], on: babbage)
        XCTAssertEqual(windows, ["/babbage"])
        XCTAssertEqual(shown, [], "this window stays where it was")
        s.openWindow = nil
        await s.choose(["command": ["open-window", "object"]], on: babbage)
        XCTAssertEqual(shown, ["babbage"], "one window: the page opens in it")
    }

    /// A view the application makes has no command table: what it can do is its frame's
    /// (inherited, in the core), so an address is still followed from it.
    func testAViewWithNoTableInheritsTheFramesCommands() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        s.frameTree = s.tree
        var shown: [String] = []
        s.handle("show-page") { _, arg in
            shown.append(arg?.string ?? "?"); return true
        }
        s.present(PaneTree(["title": "Made", "root": ["tag": "made", "kind": "control"]]))
        XCTAssertEqual(s.tree?.table, [:])
        XCTAssertNotNil(s.commandTable?["commands"]?["show-page"], "the frame's, inherited")
        await s.follow("/babbage")
        XCTAssertEqual(shown, ["babbage"])
        XCTAssertNil(s.notice)
    }
}

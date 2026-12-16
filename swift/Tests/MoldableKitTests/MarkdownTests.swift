import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// The :markdown pane drawn natively, and addresses followed through a route table.
@MainActor
final class MarkdownTests: XCTestCase {
    func session() async throws -> Session { try await routedSession() }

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

    /// A table's row is as tall as its tallest cell once that cell wraps: a long cell
    /// does not spill over the rows beside it (it did, the row kept one line's height).
    func testATableRowGrowsWithAWrappedCell() async throws {
        let s = try await session()
        let manager = FrameManager.standard()
        let ctx = PaneContext(session: s, manager: manager)
        let mctx = MarkdownContext(pane: ctx, extensions: manager.markdown, notes: [:])
        func table(_ second: String) -> JSON {
            let row: (String, String) -> JSON = { a, b in
                let a = JSON.string(a), b = JSON.string(b)
                return ["tr", [:], ["td", [:], a], ["td", [:], b]]
            }
            return ["table", [:], ["tbody", [:], row("G1", second), row("G2", "short")]]
        }
        func height(_ second: String) throws -> CGFloat {
            let renderer = ImageRenderer(content: MarkdownTable(table: table(second), ctx: mctx).frame(width: 900))
            renderer.scale = 1
            return try XCTUnwrap(renderer.nsImage).size.height
        }
        let long = String(repeating: "a cell long enough to wrap at the width a cell may have ", count: 4)
        let one = try height("short")
        let wrapped = try height(long)
        XCTAssertGreaterThan(wrapped, one * 2, "the row with a wrapped cell grows to hold its lines (\(one) → \(wrapped))")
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
            shown.append(arg?.text ?? "?"); return true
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
            shown.append(arg?.text ?? "?"); return true
        }
        await s.present(PaneTree(["title": "Made", "root": ["tag": "made", "kind": "control"]]))
        XCTAssertEqual(s.tree?.table, [:])
        XCTAssertNotNil(s.commandTable?["commands"]?["show-page"], "the frame's, inherited")
        await s.follow("/babbage")
        XCTAssertEqual(shown, ["babbage"])
        XCTAssertNil(s.notice)
    }

    func testProseSourceProjectsCleanTextAndClassifiesLinks() throws {
        var composed = AttributedString("Read ")
        var marker = AttributedString(" ✎")
        marker[SourceTextAttribute.self] = ""
        composed.append(marker)
        composed.append(AttributedString("sum "))
        let mathML = "<math><semantics><mrow><mi>x</mi><mo>+</mo><mn>1</mn></mrow><annotation>x + 1</annotation></semantics></math>"
        let figure = try XCTUnwrap(MathFigure.figure(mathml: mathML, size: 16))
        composed.append(figure.run)
        composed.append(AttributedString(" carefully."))

        XCTAssertEqual(ProseSource.passage(in: composed), "Read sum x + 1 carefully.")

        let ns = ProseSource.attributedWithAttachments(composed)
        XCTAssertTrue(ns.string.contains("✎"))
        XCTAssertTrue(ns.string.contains("\u{FFFC}"))
        XCTAssertEqual(
            ProseSource.passage(in: ns, range: NSRange(location: 0, length: ns.length)),
            "Read sum x + 1 carefully."
        )

        let pURL = try XCTUnwrap(PresentationLink.url(for: ["type": "person", "object": "ada", "title": "Ada"]))
        if case .presentation(let p) = ProseLinkKind.classify(pURL) {
            XCTAssertEqual(p["object"]?.string, "ada")
        } else {
            XCTFail("expected presentation link")
        }
        if case .internalRoute(let canCopy) = ProseLinkKind.classify(try XCTUnwrap(URL(string: "/ann:n1"))) {
            XCTAssertTrue(canCopy)
        } else {
            XCTFail("expected internal route")
        }
        if case .external = ProseLinkKind.classify(try XCTUnwrap(URL(string: "https://example.org"))) {
            // expected
        } else {
            XCTFail("expected external link")
        }
    }

    func testProseFontMappingAndHoverPolicy() throws {
        XCTAssertEqual(ProseFontSpec(for: nil), ProseFontSpec(style: .body, monospaced: false))
        XCTAssertEqual(ProseFontSpec(for: .callout), ProseFontSpec(style: .callout, monospaced: false))
        XCTAssertEqual(ProseFontSpec(for: .footnote), ProseFontSpec(style: .footnote, monospaced: false))
        XCTAssertEqual(ProseFontSpec(for: .caption2), ProseFontSpec(style: .caption2, monospaced: false))
        XCTAssertEqual(ProseFontSpec(for: .callout.monospaced()), ProseFontSpec(style: .callout, monospaced: true))

        let link = try XCTUnwrap(URL(string: "https://example.org"))
        XCTAssertFalse(ProseHoverPolicy.shouldDismiss(restingURL: link, inCard: false))
        XCTAssertFalse(ProseHoverPolicy.shouldDismiss(restingURL: nil, inCard: true))
        XCTAssertTrue(ProseHoverPolicy.shouldDismiss(restingURL: nil, inCard: false))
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
}

/// A session over the conformance fixtures' documents, as the tests of drawing and of
/// addresses use it.
@MainActor
func routedSession() async throws -> Session {
    var docs: [String: (title: String, source: String)] = [:]
    for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
    let s = Session(transport: LocalTransport(core: try Fixtures.core(), documents: docs), core: try Fixtures.core())
    await s.refreshListing()
    return s
}

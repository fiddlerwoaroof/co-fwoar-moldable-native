import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// An island's links, and the card a gesture is made in.
@MainActor
final class IslandTests: XCTestCase {
    /// A pane drawn as the server drew it: a link that presents an object (as the
    /// inspector's tree view draws them).
    let html =
        #"<ul class="g-tree"><li><a class="wl g-ent" data-eid="2604" href="/ten-categories" title="ten-categories" "#
        + #"data-pt="doctrine" data-pisa="classified a&amp;b" data-pobj="ten-categories">"#
        + #"<span class="g-ns">wiki</span>The ten categories</a></li>"#
        + #"<li><a class="dl-open" href="/graph?q=x&amp;in=1">open in explorer</a></li></ul>"#

    /// A link that presents an object points at its presentation: following it is the
    /// select gesture on it, as a click is in the browser. Any other keeps its address.
    func testALinkThatPresentsAnObjectPointsAtItsPresentation() throws {
        let rewritten = Island.presentingLinks(html)
        let links = rewritten.components(separatedBy: "<a ").dropFirst().map { Island.attributes("<a " + $0) }
        XCTAssertEqual(links.count, 2)
        let url = try XCTUnwrap(URL(string: try XCTUnwrap(links[0]["href"])))
        XCTAssertEqual(
            PresentationLink.presentation(in: url),
            ["type": "doctrine", "object": "ten-categories", "eid": 2604, "also": ["classified", "a&b"]])
        XCTAssertEqual(links[0]["data-pobj"], "ten-categories", "the rest of the tag is kept")
        XCTAssertEqual(links[1]["href"], "/graph?q=x&in=1", "a link to an address is left alone")
        XCTAssertTrue(rewritten.hasSuffix("open in explorer</a></li></ul>"))
    }

    /// A presentation in an island says the views it is drawn inside, as the browser
    /// reads them off the elements around it (`data-scope`), then those its pane is in
    /// (ticket:5b66bfa3): a gesture on it is resolved inside them.
    func testAPresentationSaysTheViewsItIsDrawnInside() throws {
        let link = #"<a href="/x" data-pt="person" data-pobj="ada">Ada</a>"#
        let html =
            #"<div data-scope="person-known person-around" class="ui-stack"><br><img src="x">"#
            + #"<ul data-scope="inner"><li>\#(link)</li></ul><p>\#(link)</p></div><p>\#(link)</p>"#
        func views(_ html: String, outer: [String] = []) throws -> [[String]?] {
            try Island.presentingLinks(html, views: outer).components(separatedBy: "<a ").dropFirst().map {
                let href = try XCTUnwrap(Island.attributes("<a " + $0)["href"])
                return PresentationLink.presentation(in: try XCTUnwrap(URL(string: href)))?["views"]?.array?.compactMap(\.string)
            }
        }
        XCTAssertEqual(
            try views(html), [["inner", "person-known", "person-around"], ["person-known", "person-around"], nil],
            "innermost first; an element that is closed is no longer around; outside every view, none")
        XCTAssertEqual(
            try views(html, outer: ["outer", "person-known"]),
            [
                ["inner", "person-known", "person-around", "outer"], ["person-known", "person-around", "outer"],
                ["outer", "person-known"],
            ],
            "then the views the pane itself is in, each said once")
        XCTAssertEqual(try views(self.html), [nil, nil], "markup that names no view: as before")
        XCTAssertTrue(Island.presentingLinks(html).hasSuffix("Ada</a></p>"), "the rest of the markup is kept")
        XCTAssertEqual(Island.presentingLinks("a < b <!-- c --> <p>x"), "a < b <!-- c --> <p>x")
    }

    /// The text read from the HTML keeps those links (the reader keeps any scheme).
    func testTheTextKeepsThePresentationsLink() throws {
        Island.cache = [:]
        let text = Island.attributed(html)
        let urls = text.runs.compactMap(\.link)
        XCTAssertTrue(urls.contains { $0.scheme == PresentationLink.scheme }, "\(urls)")
        XCTAssertTrue(text.characters.contains("T"))
    }

    /// The text takes the colours of where it is drawn: the reader's fixed black (unseen
    /// on a dark background) is not kept, nor its colour behind the text.
    @MainActor
    func testTheTextTakesItsColoursFromWhereItIsDrawn() {
        Island.cache = [:]
        let text = Island.attributed("<pre class=\"source-text\">page one</pre><p style=\"color: black\">said</p>")
        XCTAssertTrue(text.characters.contains("p"))
        for run in text.runs {
            #if os(macOS)
            XCTAssertNil(run.appKit.foregroundColor)
            XCTAssertNil(run.appKit.backgroundColor)
            #endif
            XCTAssertNil(run.foregroundColor)
        }
    }

    /// What a gesture made in a card says: which card, so what it opens goes to its right.
    func testAGestureMadeInACardSaysWhichCard() throws {
        var ctx = PaneContext(
            session: Session(transport: HTTPTransport(base: URL(string: "http://moldable.invalid")!), core: try Core()),
            manager: .standard())
        XCTAssertEqual(ctx.given, [:], "outside a card: nothing")
        ctx.depth = 1
        XCTAssertEqual(ctx.given, ["depth": 1])
    }
}

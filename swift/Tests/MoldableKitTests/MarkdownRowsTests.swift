import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// A long document's rows (`MarkdownRows.swift`): drawn as the blocks drawn whole are, each
/// knowing the heading it is under and the places in it.
@MainActor
final class MarkdownRowsTests: XCTestCase {
    static let doc: JSON = [
        "doc",
        ["footnotes": ["1": [["p", [:], "in 1843"], ["p", [:], "or after"]], "2": [["p", [:], "again"]]], "order": ["1", "2"]],
        ["h", ["level": 1, "id": "top"], "A document"],
        ["p", [:], "Its opening, with a note", ["fnref", ["id": "1"]], "."],
        ["h", ["level": 2, "id": "lists"], "Lists"],
        [
            "ol", ["start": 9],
            ["li", [:], ["p", [:], "nine"], ["p", [:], "and more of it"], ["p", [:], "with a ", ["mark", ["id": "m1"]], "place"]],
            [
                "li", [:], ["p", [:], "ten"],
                ["ul", ["tight": true], ["li", [:], "under it"], ["li", [:], "beside that", ["pre", [:], "(+ 1 2)\n"]], ["li", [:]]],
                ["p", [:], "and after"],
            ],
            ["li", [:], ["ul", [:], ["li", [:], ["p", [:], "at once another list"]]]],
        ],
        ["blockquote", [:], ["h", ["level": 3, "id": "quoted"], "Quoted"], ["p", [:], "said"]],
        ["hr", [:]],
        ["h", ["level": 2, "id": "lists"], "Lists, by an id another has"],
        ["p", [:], "The end."],
    ]

    private func context() async throws -> MarkdownContext {
        let manager = FrameManager.standard()
        manager.markdown.inline("mark") { _, _ in AttributedString("*") }
        manager.markdown.anchor("mark") { $0.markdownAttrs["id"]?.string }
        return MarkdownContext(
            pane: PaneContext(session: try await routedSession(), manager: manager), extensions: manager.markdown, notes: ["1": 1, "2": 2])
    }

    func testARowForEachBlock() async throws {
        let ctx = try await context()
        let rows = ctx.rows(Self.doc, of: "a")
        XCTAssertEqual(
            rows.map(\.id),
            ["top", "a row 1", "lists"] + (3...17).map { "a row \($0)" } + ["fn-1", "fn-2"])
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        func markers(_ i: Int) -> [String] { rows[i].markers.map { $0.shown ? $0.text : "(\($0.text))" } }
        XCTAssertEqual(
            (3...11).map(markers),
            [
                ["9."], ["(9.)"], ["(9.)"], ["10."], ["(10.)", "•"], ["(10.)", "•"], ["(10.)", "(•)"], ["(10.)", "•"], ["(10.)"],
            ])
        XCTAssertEqual(markers(12), ["11.", "•"], "an item that is a list at once: both its markers, in one row")
        XCTAssertEqual(rows[3].below, 10)
        XCTAssertEqual(rows[5].below, 8, "between the items of a loose list")
        XCTAssertEqual(rows[7].below, 4, "and of a tight one")

        // the place in a row, and the headings in one, name the row that holds them
        let places = PagePlaces()
        places.hold(rows, of: "a")
        XCTAssertEqual(places.row(holding: "m1"), "a row 5")
        XCTAssertEqual(places.row(holding: "quoted"), "a row 13")
        XCTAssertNil(places.row(holding: "top"), "a row's own id is gone to as it is")
        XCTAssertNil(places.row(holding: "lists"), "and one two headings have is the first's")
        places.hold([], of: "a")
        XCTAssertNil(places.row(holding: "m1"))

        XCTAssertEqual(rows[1].section, "top")
        XCTAssertEqual(rows[12].section, "lists")
        XCTAssertEqual(rows[14].section, "quoted")
    }

    /// The rows are where the blocks are: the two drawings are the same picture.
    func testTheRowsAreDrawnAsTheBlocksAre() async throws {
        let ctx = try await context()
        let pane: JSON = ["tag": "markdown", "kind": "control", "object": "a", "doc": Self.doc]
        func picture(_ view: some View) throws -> NSBitmapImageRep {
            let renderer = ImageRenderer(
                content: view.frame(width: 500, height: 900, alignment: .topLeading).background(.white).environment(\.colorScheme, .light))
            renderer.scale = 1
            return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        }
        let whole = try picture(MarkdownPane(pane: pane, ctx: ctx.pane))
        let rows = try picture(MarkdownRowsView(rows: ctx.rows(Self.doc, of: "a"), name: "a", ctx: ctx))
        if let dir = ProcessInfo.processInfo.environment["MOLDABLE_SNAPSHOTS"] {
            for (name, image) in [("whole", whole), ("rows", rows)] {
                try image.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent("markdown-\(name).png"))
            }
        }
        var differing = 0
        for y in 0..<whole.pixelsHigh {
            for x in 0..<whole.pixelsWide {
                let (a, b) = (whole.colorAt(x: x, y: y), rows.colorAt(x: x, y: y))
                if abs((a?.brightnessComponent ?? 0) - (b?.brightnessComponent ?? 0)) > 0.2 { differing += 1 }
            }
        }
        XCTAssertEqual(differing, 0)
    }

    /// What is being read is asked of the rows drawn: what one says is so of those before it
    /// or after it, though they are drawn no more.
    func testTheHeadingBeingReadIsTheLastRowsAboveTheLine() async throws {
        let ctx = try await context()
        let session = ctx.pane.session
        await session.show("own")
        let rows = ctx.rows(Self.doc, of: "a")
        let place = ReadingPlace()
        place.lay(rows, in: session)
        XCTAssertNil(session.reading, "nothing is said before a row is drawn")
        place.row(rows[0].id, isAbove: true, in: session)
        place.row(rows[1].id, isAbove: false, in: session)
        XCTAssertEqual(session.reading, "top")
        // jumped over the heading: never drawn, and what is drawn is under it
        place.row(rows[9].id, isAbove: false, in: session)
        place.row(rows[8].id, isAbove: true, in: session)
        XCTAssertEqual(session.reading, "lists")
        // back to the top: the rows below say nothing, the first that is not above is enough
        place.row(rows[1].id, isAbove: false, in: session)
        XCTAssertEqual(session.reading, "top")
        place.row(rows[14].id, isAbove: true, in: session)
        XCTAssertEqual(session.reading, "quoted")
        place.passed(in: session)
        XCTAssertEqual(session.reading, "lists", "the last heading's id")
        // drawn again with no word of moving: as it last was
        place.row(rows[1].id, in: session)
        XCTAssertEqual(session.reading, "top")
    }
}

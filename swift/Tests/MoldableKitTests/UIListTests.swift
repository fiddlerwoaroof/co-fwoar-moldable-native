import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// The list of the UIs as a document (`uis`), and what it is made of that a port had
/// not drawn: a `:link` pane's several links, the ways to a new UI.
@MainActor
final class UIListTests: XCTestCase {
    /// ticket:fccecb5d: `show-ui` that names no UI shows the document that lists them —
    /// the core says which — and the ways to a new one there: the server's designer on
    /// a UI by its name, shown as a view's is.
    func testNoUIInParticularIsTheListOfThemAndTheDesignerOpensOnOneByName() async throws {
        let (s, server) = try await TableGridImportTests().session()
        await s.show("own")
        XCTAssertEqual(try Fixtures.core().document(shownBy: ["show-ui", ""]), "uis")
        XCTAssertEqual(try Fixtures.core().document(shownBy: ["show-ui", "browse"]), "browse")
        XCTAssertNil(try Fixtures.core().document(shownBy: ["show-page", "x"]))
        server.drawn = []
        await s.run(["show-ui", ""])
        XCTAssertEqual(server.drawn, ["uis"], "the list is a document as any other is")

        await s.show("own")
        server.drawn = []
        await s.run(["design-ui", "a-new-one"])
        XCTAssertEqual(s.molding?.address, "/ui/a-new-one?design=1")
        XCTAssertEqual(server.drawn, [], "nothing is drawn: the designer is shown over what is")
        XCTAssertEqual(MoldedView(document: "view:wine card").address, "/ui/view:wine%20card?design=1")
        await s.molded()
        XCTAssertNil(s.molding)
        // the one shown, from the menu bar
        await s.run(["design-shown"])
        XCTAssertEqual(s.molding?.address, "/ui/own?design=1")
        await s.molded()
        // asking a model for one is the browser's designer's: said plainly, nothing opened
        await s.run(["ask-for-ui", "the poets by year"])
        XCTAssertNil(s.molding)
        XCTAssertEqual(s.notice, "Asking for a UI is done in the browser's designer: not here yet.")
    }

    /// A `:link` pane holds one link, or one for each row of its source (`links`).
    func testALinkPaneDrawsEachOfItsLinks() async throws {
        let one: JSON = ["tag": "link", "address": "/ui/browse", "label": "Browse"]
        XCTAssertEqual(LinkPane.links(of: one).map(\.address), ["/ui/browse"])
        let several: JSON = [
            "tag": "link", "address": "/ui/browse", "label": "browse",
            "links": [["address": "/ui/browse", "label": "browse"], ["address": "/ui/query", "label": ""]],
        ]
        XCTAssertEqual(LinkPane.links(of: several).map(\.address), ["/ui/browse", "/ui/query"])
        XCTAssertEqual(LinkPane.links(of: several).map(\.label), ["browse", "/ui/query"], "an address says itself where no label does")
        XCTAssertTrue(LinkPane.links(of: ["tag": "link", "address": "", "label": ""]).isEmpty, "a source with no row draws nothing")
        let (s, _) = try await TableGridImportTests().session()
        let ctx = PaneContext(session: s, manager: .standard())
        let image = try XCTUnwrap(ImageRenderer(content: ctx.draw(several).frame(width: 300)).nsImage)
        let single = try XCTUnwrap(ImageRenderer(content: ctx.draw(one).frame(width: 300)).nsImage)
        XCTAssertGreaterThan(image.size.height, single.size.height, "each link on a line of its own")
    }
}

import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

final class FrameTests: XCTestCase {
    // a frame as the wiki's shell is made: an aside, a main column with empty places
    let frame = PaneTree([
        "title": "Shell",
        "root":
            [
                "tag": "region", "kind": "container", "props": ["name": "shell"],
                "children": [
                    [
                        "tag": "el", "kind": "container", "props": ["tag": "aside"],
                        "children": [
                            ["tag": "links", "kind": "control", "props": ["items": [["Index", "/index", "route:index"]]]]
                        ],
                    ],
                    [
                        "tag": "el", "kind": "container", "props": ["tag": "main"],
                        "children": [
                            ["tag": "el", "kind": "container", "props": ["tag": "article", "id": "article"], "children": []],
                            ["tag": "el", "kind": "container", "props": ["tag": "nav", "id": "toc", "hidden": true], "children": []],
                            ["tag": "el", "kind": "container", "props": ["id": "behaviours", "hidden": true], "children": []],
                            ["tag": "el", "kind": "container", "props": ["tag": "script", "id": "data"], "children": []],
                        ],
                    ],
                ],
            ],
    ])

    func region(_ name: String, _ text: String) -> JSON {
        [
            "tag": "region", "kind": "container", "props": ["name": .string(name)],
            "children": [["tag": "text", "kind": "text", "text": [.string(text)]]],
        ]
    }

    func testARegionIsPlacedWhereItsNameIsAnElementsID() throws {
        let page = PaneTree([
            "title": "Page",
            "root": [
                "tag": "stack", "kind": "container",
                "children": [
                    region("article", "the article"), region("toc", "contents"), region("elsewhere", "no place"),
                ],
            ],
        ])
        let root = try XCTUnwrap(frame.placing(page))
        let main = root.children[1]
        XCTAssertEqual(main.children[0]["placed"]?.string, "article")
        XCTAssertEqual(main.children[0].children.first?.props["name"]?.string, "article")
        XCTAssertEqual(main.children[1]["placed"]?.string, "toc", "a hidden place is filled, and so shown")
        XCTAssertNil(main.children[2]["placed"])
        XCTAssertEqual(root.children.last?.props["name"]?.string, "elsewhere", "a region with no place follows")
    }

    func testAUIWithNoRegionsFillsThePlaceNamed() throws {
        let graph = PaneTree(["title": "Graph", "root": ["tag": "text", "kind": "text", "text": ["a graph"]]])
        let root = try XCTUnwrap(frame.placing(graph, otherwise: "article"))
        XCTAssertEqual(root.children[1].children[0].children.first?.tag, "text")
        XCTAssertEqual(frame.placing(graph), frame.root, "with nowhere named, nothing is placed")
    }

    func testTheAsideIsTheSidebar() throws {
        let root = try XCTUnwrap(frame.root)
        let (aside, rest) = FrameParts.parts(root)
        XCTAssertEqual(aside?.props["tag"]?.string, "aside")
        XCTAssertEqual(rest.children.map { $0.props["tag"]?.string }, ["main"])
    }

    /// What is complementary to the page (the browser's rail: an element whose role says
    /// so) is taken out of the main column, to be drawn beside it — once something is
    /// placed in it.
    func testWhatIsComplementaryIsDrawnBesideThePage() throws {
        func frame(placed: Bool) -> JSON {
            var toc: [String: JSON] = [
                "tag": "el", "kind": "control", "props": ["id": "toc", "hidden": true],
                "children": [["tag": "text", "kind": "text", "text": ["toc"]]],
            ]
            if placed { toc["placed"] = true }
            return [
                "tag": "stack", "kind": "container",
                "children": [
                    [
                        "tag": "el", "kind": "control", "props": ["tag": "main"],
                        "children": [
                            ["tag": "el", "kind": "control", "props": ["id": "article"], "children": []],
                            [
                                "tag": "el", "kind": "control",
                                "props": ["id": "rail", "attrs": ["role": "complementary"]],
                                "children": [.object(toc)],
                            ],
                        ],
                    ]
                ],
            ]
        }
        let (side, rest) = FrameParts.complementary(frame(placed: true))
        XCTAssertEqual(side?.props["id"]?.string, "rail")
        XCTAssertEqual(rest.children[0].children.map { $0.props["id"]?.string }, ["article"])
        let (none, kept) = FrameParts.complementary(frame(placed: false))
        XCTAssertNil(none, "nothing placed in it: nothing beside the page")
        XCTAssertEqual(kept, frame(placed: false))
    }

    @MainActor
    func testBehavioursAndEmptyIslandsDrawNothing() throws {
        let m = FrameManager.standard()
        let session = Session(transport: LocalTransport(core: try Core(), documents: [:]), core: try Core())
        let ctx = PaneContext(session: session, manager: m)
        for pane: JSON in [
            ["tag": "router", "kind": "behaviour", "html": "<span data-behaviour=\"router\"></span>"],
            ["tag": "contents", "kind": "view", "html": "  "],
        ] {
            // under a bar 10 points high: what draws nothing adds nothing to it
            let stack = VStack(spacing: 0) {
                Color.red.frame(height: 10); m.view(for: pane, in: ctx)
            }.frame(width: 200)
            let size = try XCTUnwrap(ImageRenderer(content: stack).nsImage).size
            XCTAssertEqual(size.height, 10, "\(pane.tag) draws nothing")
        }
    }

    func testPaneTreeFindsBehaviourNodesAndResolvesStateProps() {
        let tree = PaneTree([
            "title": "Page",
            "state": ["page": "example-concept"],
            "root": [
                "tag": "stack", "kind": "container",
                "children": [
                    [
                        "tag": "region", "kind": "container", "props": ["name": "page-behaviours"],
                        "children": [
                            [
                                "tag": "annotate-selection", "kind": "behaviour",
                                "props": ["object": ["state", "page"]],
                                "object": "example-concept",
                            ]
                        ],
                    ]
                ],
            ],
        ])
        let pane = try? XCTUnwrap(tree.behaviour("annotate-selection"))
        XCTAssertEqual(pane?["object"]?.string, "example-concept")
        XCTAssertEqual(pane.flatMap { tree.resolvedProp("object", in: $0)?.string }, "example-concept")
        XCTAssertNil(tree.behaviour("no-such-behaviour"))
    }
}

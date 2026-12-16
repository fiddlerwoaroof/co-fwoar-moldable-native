import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// A server that says what its trees were drawn over ("basis"), and answers for a view
/// left pending; what it was asked, and whether it is there, is the test's to say.
final class Viewing: Transport, @unchecked Sendable {
    let inner: Transport
    var basis = "1"
    var fails: Error?
    var asked: [JSON] = []
    var trees = 0
    var about: [[String]] = []
    var answer: JSON = [:]
    init(_ inner: Transport) { self.inner = inner }
    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }
    func panes(name: String, state: JSON) async throws -> PaneTree {
        trees += 1
        var tree = try await inner.panes(name: name, state: state)
        tree.extras["basis"] = .string(basis)
        return tree
    }
    func view(_ request: JSON) async throws -> JSON {
        asked.append(request)
        if let fails { throw fails }
        return try await inner.view(request)
    }
    func applicable(name: String, objects: [String], state: JSON) async throws -> JSON? {
        about.append(objects)
        return answer
    }
}

/// An inspector's pane has the view it shows, and says what to ask for the others
/// (ticket:aec13c06): each is asked for when its tab is chosen.
@MainActor
final class PendingViewTests: XCTestCase {
    var dir: URL!
    static let inspecting = """
        {:ui/title "I" :ui/state {:who "ada"} :ui/layout [:inspector {:slot :who}]}
        """

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-views-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func session(copied: Bool = false) async throws -> (Session, Viewing) {
        let inputs = try Fixtures.inputs
        let server = Viewing(
            LocalTransport(
                core: try Fixtures.core(), documents: ["i": ("I", Self.inspecting)],
                snapshot: try XCTUnwrap(inputs["snapshot"]).serialized,
                library: (inputs["library"]?.object ?? [:]).compactMapValues(\.string)))
        let s = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        if copied { _ = await s.sync() }
        await s.show("i")
        return (s, server)
    }

    private func views(_ s: Session) throws -> [JSON] {
        try XCTUnwrap(s.tree?.root?["inspecting"]?["views"]?.array)
    }

    /// The heading keeps to the column it is in, with both ways to mold a view in it: what
    /// was wider was drawn centred, its first letters cut off. Segments where there is
    /// room, a menu where there is not.
    func testAnInspectorIsNoWiderThanItsColumn() async throws {
        let (s, _) = try await session()
        var inspecting = try XCTUnwrap(s.tree?.root?["inspecting"]?.object)
        let gadget: JSON = ["class": "push-button", "activate": ["no-such-command"], "label": "molds it"]
        for titles in [["Works", "Circle", "Links", "Facts", "Similar"], (1...12).map { "A longer title \($0)" }] {
            inspecting["views"] = .array(
                titles.map { ["title": .string($0), "design": gadget, "pane": ["class": "text", "text": "x"]] })
            inspecting["new-view"] = gadget
            let view = InspectedObject(
                inspecting: .object(inspecting), ctx: PaneContext(session: s, manager: .standard()), scrolls: true, close: gadget)
            let fitted = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 340, height: 600))
            XCTAssertLessThanOrEqual(fitted.width, 340, "\(titles.count) views")
        }
    }

    /// What a view drew of an object presents it, and is answered for as any presentation
    /// is (ticket:69c71ea7): the region has the object's menu.
    func testAViewPresentsItsObject() async throws {
        let (s, _) = try await session()
        var regions: [JSON] = []
        func walk(_ x: JSON) {
            regions += x["presents"]?.array ?? []
            switch x {
            case .object(let o): o.values.forEach(walk)
            case .array(let a): a.forEach(walk)
            default: break
            }
        }
        walk(try XCTUnwrap(try views(s)[0]["pane"]))
        let region = try XCTUnwrap(regions.first)
        XCTAssertTrue(region.isPresentation)
        XCTAssertEqual(region["object"], "ada")
        XCTAssertFalse(s.answer(for: region).menu.isEmpty)
    }

    /// A core older than the code that calls it is said, not taken for nothing to be done.
    func testACoreThatCannotAnswerIsSaid() async throws {
        let script = try Core.bundledScript()
        let core = Core(script: { script + "\n;delete globalThis.moldableCore.answers;" })
        let basis = Interaction.Basis()
        XCTAssertThrowsError(
            try core.answers(of: [["object": "ada", "type": "person"]], and: [], table: [:], basis: basis)
        ) { XCTAssertTrue("\($0)".contains("older than its code"), "\($0)") }
    }

    func testAViewIsAskedForWhenItIsChosenAndThenKept() async throws {
        let (s, server) = try await session()
        let views = try views(s)
        XCTAssertGreaterThan(views.count, 1)
        XCTAssertNotNil(views[0]["pane"])
        XCTAssertNil(views[0]["pending"])
        for view in views.dropFirst() {
            XCTAssertNil(view["pane"])
            XCTAssertEqual(view["pending"]?["view"], view["tag"])
        }
        XCTAssertEqual(server.asked, [], "nothing is asked for before it is chosen")

        let (drawing, trees, back) = (s.drawing, server.trees, s.historyState)
        let made = try await s.view(views[1])
        let pane = try XCTUnwrap(made)
        XCTAssertFalse(pane.tag.isEmpty)
        XCTAssertEqual(server.asked.count, 1)
        XCTAssertEqual(server.asked[0]["path"], "/api/ui-view")
        XCTAssertEqual(server.asked[0]["body"]?["name"], "i")
        XCTAssertEqual(server.asked[0]["body"]?["object"], "ada")
        XCTAssertEqual(server.asked[0]["body"]?["form"], "pane")
        XCTAssertEqual(s.drawing, drawing, "what is shown is not drawn again")
        XCTAssertEqual(server.trees, trees)
        XCTAssertEqual(s.historyState, back, "nor is it an address, or one to go back from")

        // chosen again, it is at hand; and so it is when the UI is drawn again over the same thing
        let again = try await s.view(views[1])
        XCTAssertEqual(again, pane)
        await s.redraw()
        XCTAssertNotEqual(s.drawing, drawing)
        _ = try await s.view(try self.views(s)[1])
        XCTAssertEqual(server.asked.count, 1)
        // drawn over something else, it is asked for again
        server.basis = "2"
        await s.redraw()
        _ = try await s.view(try self.views(s)[1])
        XCTAssertEqual(server.asked.count, 2)
    }

    func testWithTheServerOutOfReachAViewIsTheCopys() async throws {
        let (s, server) = try await session(copied: true)
        let view = try views(s)[1]
        let online = try await s.view(view)
        server.basis = "2"
        await s.redraw()
        server.fails = Flaky.Down()
        let offline = try await s.view(view)
        XCTAssertNotNil(offline)
        XCTAssertEqual(offline, online, "the core's pane is the server's")

        // what refuses is not gone around
        server.fails = HTTPTransport.Refused(status: 403, message: "no")
        do {
            _ = try await s.view(view)
            XCTFail("a refusal is said")
        } catch let refused as HTTPTransport.Refused {
            XCTAssertEqual(refused.status, 403)
        }
    }

    func testAUIDrawnFromTheCopyAsksTheServerForNoView() async throws {
        let (s, server) = try await session(copied: true)
        let tree = try XCTUnwrap(s.tree)
        let made = try await s.view(try views(s)[1], in: DrawnUI(name: "i", tree: tree, offline: true))
        XCTAssertNotNil(made)
        XCTAssertEqual(server.asked, [])
    }

    func testWithNoCopyWhatWentWrongIsSaid() async throws {
        let (s, server) = try await session()
        server.fails = Flaky.Down()
        do {
            _ = try await s.view(try views(s)[1])
            XCTFail("there is nothing to draw it from")
        } catch is Flaky.Down {}
    }

    func testWhatAViewsCommandsMayDoIsLaidOverWhatTheTreesMay() {
        let tree: JSON = ["1": ["ada": true], "commands": ["always": true, "ring": ["ada": true]]]
        let more: JSON = ["1": ["grace": true], "2": ["x": "y"], "commands": ["always": ["ada": true], "ring": ["grace": true]]]
        XCTAssertEqual(
            tree.answers(with: more),
            ["1": ["ada": true, "grace": true], "2": ["x": "y"], "commands": ["always": true, "ring": ["ada": true, "grace": true]]])
        XCTAssertEqual(tree.answers(with: [:]), tree)
    }

    /// On the screen: a view with no pane asks for it as it appears.
    func testAPendingViewIsDrawnOnceItComes() async throws {
        let (s, server) = try await session()
        let inspecting = try XCTUnwrap(s.tree?.root?["inspecting"])
        var only = try XCTUnwrap(inspecting.object)
        only["views"] = .array([try views(s)[1]])
        let view = InspectedObject(inspecting: .object(only), ctx: PaneContext(session: s, manager: .standard()))
        let host = NSHostingView(rootView: view.frame(width: 500))
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 500, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let before = host.fittingSize.height
        for _ in 0..<200 where server.asked.isEmpty || host.fittingSize.height <= before { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(server.asked.count, 1)
        XCTAssertGreaterThan(host.fittingSize.height, before, "its pane is taller than the sign of waiting")
    }
}

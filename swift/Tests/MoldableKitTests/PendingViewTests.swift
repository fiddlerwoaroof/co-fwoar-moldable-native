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
    /// How long a view's answer takes to come (a slow link: Iroh).
    var slow: Duration?
    /// The graph the copy is synced from, where it is not the one the server draws over
    /// (one that lacks what is inspected: an object the server lays over its graph).
    var copy: String?
    init(_ inner: Transport) { self.inner = inner }
    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func snapshot() async throws -> String {
        if let copy { return copy }
        return try await inner.snapshot()
    }
    func library() async throws -> [String: String] { try await inner.library() }
    func panes(name: String, state: JSON) async throws -> PaneTree {
        trees += 1
        var tree = try await inner.panes(name: name, state: state)
        tree.extras["basis"] = .string(basis)
        return tree
    }
    func view(_ request: JSON) async throws -> JSON {
        asked.append(request)
        if let slow { try await Task.sleep(for: slow) }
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

    private func session(copied: Bool = false, copy: String? = nil) async throws -> (Session, Viewing) {
        let inputs = try Fixtures.inputs
        let server = Viewing(
            LocalTransport(
                core: try Fixtures.core(), documents: ["i": ("I", Self.inspecting)],
                snapshot: try XCTUnwrap(inputs["snapshot"]).serialized,
                library: (inputs["library"]?.object ?? [:]).compactMapValues(\.string)))
        server.copy = copy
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

    /// A graph that lacks what the inspector shows (ticket:8b8ad441: an upload, which the
    /// server lays over its graph and the copy never has).
    private var lacking: String {
        get throws { try XCTUnwrap(try Fixtures.json("sync")["copy"]?.string) }
    }

    /// The view asked for, or nil where it had not ended within `wait`.
    private func ended(
        within wait: Duration, _ s: Session, _ entry: JSON
    ) async -> Result<JSON?, Error>? {
        let asking = Task { () -> Result<JSON?, Error> in
            do { return .success(try await s.view(entry)) } catch { return .failure(error) }
        }
        return await Session.within(wait, asking)
    }

    /// Over a slow link the server misses `patience`; where the copy has no such object
    /// its "no such view" is not the answer: the server's, when it comes, is
    /// (ticket:8b8ad441).
    func testAViewTheCopyLacksIsTheServersThoughItComesLate() async throws {
        let (s, server) = try await session(copied: true, copy: try lacking)
        s.patience = .milliseconds(20)
        server.slow = .milliseconds(300)
        let made = await ended(within: .seconds(10), s, try views(s)[1])
        let pane = try XCTUnwrap(try XCTUnwrap(made, "it ends").get(), "the server's view, not none")
        XCTAssertFalse(pane.tag.isEmpty)
        XCTAssertEqual(server.asked.count, 1)
    }

    /// A server that never answers: the view ends all the same, saying so — never a
    /// sign of waiting for ever (ticket:8b8ad441).
    func testAViewTheServerNeverAnswersEndsInAProblem() async throws {
        for copy in [nil, try lacking] {
            let (s, server) = try await session(copied: copy != nil, copy: copy)
            s.patience = .milliseconds(20)
            s.viewWait = .milliseconds(300)
            server.slow = .seconds(30)
            let made = await ended(within: .seconds(5), s, try views(s)[1])
            switch try XCTUnwrap(made, "it ends (copy: \(copy != nil))") {
            case .success(let pane): XCTFail("nothing to draw it from, yet \(String(describing: pane))")
            case .failure(let error):
                XCTAssertTrue(error is Session.ViewNotAnswered, "\(error)")
                XCTAssertFalse(plainly(error).isEmpty)
            }
        }
    }

    /// The server's answer that comes after the copy drew the view first, or after the
    /// asker went (its tab left, the UI drawn again), is kept: asked for again, the view
    /// is at hand, and the server is not asked again.
    func testALateAnswerIsKept() async throws {
        let (s, server) = try await session(copied: true)
        s.patience = .milliseconds(20)
        server.slow = .milliseconds(200)
        let view = try views(s)[1]
        let first = try await s.view(view)
        XCTAssertNotNil(first, "the copy's, drawn first")
        XCTAssertEqual(server.asked.count, 1)
        try await Task.sleep(for: .milliseconds(600))
        let again = try await s.view(view)
        XCTAssertNotNil(again)
        XCTAssertEqual(server.asked.count, 1, "the late answer was kept")

        // the asker gone before any answer: what came is kept all the same
        let (t, other) = try await session(copied: false)
        other.slow = .milliseconds(200)
        let gone = Task { try await t.view(try self.views(t)[1]) }
        try await Task.sleep(for: .milliseconds(50))
        gone.cancel()
        _ = try? await gone.value
        try await Task.sleep(for: .milliseconds(600))
        let back = await ended(within: .milliseconds(100), t, try views(t)[1])
        XCTAssertNotNil(try XCTUnwrap(back, "at hand at once").get())
        XCTAssertEqual(other.asked.count, 1)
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

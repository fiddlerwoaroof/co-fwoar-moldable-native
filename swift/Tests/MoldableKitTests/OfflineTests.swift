import XCTest

@testable import MoldableCore

/// A transport that can be taken down, as a server out of reach is.
final class Flaky: Transport, @unchecked Sendable {
    struct Down: Error, CustomStringConvertible { var description: String { "the server is down" } }
    let inner: Transport
    var down = false
    init(_ inner: Transport) { self.inner = inner }
    func check() throws { if down { throw Down() } }
    func listing() async throws -> [UIEntry] { try check(); return try await inner.listing() }
    func panes(name: String, state: JSON) async throws -> PaneTree { try check(); return try await inner.panes(name: name, state: state) }
    func snapshot() async throws -> String { try check(); return try await inner.snapshot() }
    func library() async throws -> [String: String] { try check(); return try await inner.library() }
    func read(_ path: String, _ query: [URLQueryItem]) async throws -> JSON {
        try check()
        return try await inner.read(path, query)
    }
    func acceptPanes(command: String, supplied: JSON, asking: JSON?) async throws -> JSON? {
        try check()
        return try await inner.acceptPanes(command: command, supplied: supplied, asking: asking)
    }
}

/// A transport that says when a tree is asked of it, while the answer is still awaited.
final class Watched: Transport, @unchecked Sendable {
    let inner: Transport
    var asked: (@MainActor () -> Void)?
    init(_ inner: Transport) { self.inner = inner }
    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func panes(name: String, state: JSON) async throws -> PaneTree {
        if let asked { await MainActor.run { asked() } }
        return try await inner.panes(name: name, state: state)
    }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }
}

/// A server that says which tested translators apply (`answer`), or refuses to.
final class Answering: Transport, @unchecked Sendable {
    let inner: Transport
    var answer: JSON = ["1": ["ada": true]]
    var refuses = false
    var asked: [(name: String, objects: [String])] = []
    init(_ inner: Transport) { self.inner = inner }
    func listing() async throws -> [UIEntry] { try await inner.listing() }
    /// A command its trees say has a condition (`"tested"`), as one with a `:when` has.
    var conditioned: String?
    func panes(name: String, state: JSON) async throws -> PaneTree {
        var tree = try await inner.panes(name: name, state: state)
        if let conditioned, var table = tree.table.object, var commands = table["commands"]?.object,
            var command = commands[conditioned]?.object
        {
            command["tested"] = true
            commands[conditioned] = .object(command)
            table["commands"] = .object(commands)
            tree.table = .object(table)
        }
        return tree
    }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }
    func applicable(name: String, objects: [String]) async throws -> JSON? {
        asked.append((name, objects))
        if refuses { throw HTTPTransport.Refused(status: 403, message: "this capability does not allow reading the whole graph") }
        return answer
    }
    /// The states it was told the UI was in.
    var states: [JSON] = []
    func applicable(name: String, objects: [String], state: JSON) async throws -> JSON? {
        states.append(state)
        return try await applicable(name: name, objects: objects)
    }
}

/// A server that keeps output records: its trees' panes say their tokens, and one drawn
/// again for a port that holds a pane is sent without it.
final class Keeping: Transport, @unchecked Sendable {
    var second = "two"
    /// What each request said was held; how many whole trees were asked for.
    var known: [JSON] = []
    var whole = 0
    /// Leaves out a pane nobody holds.
    var lies = false

    private func tree() -> JSON {
        let b = second == "two" ? "b1" : "b2"
        return [
            "title": "Doc", "source": "{}",
            "root": [
                "tag": "stack", "kind": "container", "uid": "root", "token": second == "two" ? "r1" : "r2",
                "children": [
                    ["tag": "text", "kind": "text", "uid": "root.0", "token": "a1", "text": ["one"]],
                    ["tag": "text", "kind": "text", "uid": "root.1", "token": .string(b), "text": [.string(second)]],
                ],
            ],
        ]
    }

    func listing() async throws -> [UIEntry] { [UIEntry(name: "doc", title: "Doc")] }
    func snapshot() async throws -> String { "{}" }
    func library() async throws -> [String: String] { [:] }
    func panes(name: String, state: JSON) async throws -> PaneTree {
        whole += 1
        known.append(.null)
        return PaneTree(tree())
    }
    func panes(name: String, state: JSON, known held: JSON) async throws -> PaneTree {
        known.append(held)
        func strip(_ pane: JSON) -> JSON {
            guard case .object(var o) = pane, let uid = o["uid"]?.string, let token = o["token"] else { return pane }
            if held[uid] == token { return ["uid": .string(uid), "token": token, "reuse": true] }
            if let children = o["children"]?.array { o["children"] = .array(children.map(strip)) }
            return .object(o)
        }
        var out = tree()
        if lies, case .object(var o) = out {
            o["root"] = ["uid": "root", "token": "never", "reuse": true]
            out = .object(o)
        } else if case .object(var o) = out, let root = o["root"] {
            o["root"] = strip(root)
            out = .object(o)
        }
        return PaneTree(out)
    }
}

/// Phase 3: reading without the server. The "server" here is the core over the
/// fixtures (LocalTransport); the session under test keeps its own copy and its own
/// core, which starts with no graph at all.
@MainActor
final class OfflineTests: XCTestCase {
    var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-offline-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func server(adding more: [String: String] = [:]) throws -> Flaky {
        let inputs = try Fixtures.inputs
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        for (name, source) in more { docs[name] = (name, source) }
        return Flaky(
            LocalTransport(
                core: try Fixtures.core(), documents: docs,
                snapshot: try XCTUnwrap(inputs["snapshot"]).serialized,
                library: (inputs["library"]?.object ?? [:]).compactMapValues(\.string)))
    }

    func testAnotherScreenOnItsWayIsToldFromTheSameOneDrawnAgain() async throws {
        let server = Watched(try server())
        let session = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        var seen: [[Bool]] = []
        server.asked = { seen.append([session.loading, session.arriving]) }

        await session.show("own", state: ["who": "grace"])
        XCTAssertEqual(seen, [[true, true]], "another screen is arriving: what is shown is veiled at once")
        XCTAssertFalse(session.loading)
        XCTAssertFalse(session.arriving)

        await session.redraw()
        XCTAssertEqual(seen.last, [true, false], "the same screen drawn again is not another arriving")
        XCTAssertFalse(session.arriving)
    }

    func testALaunchBeginsFromTheFrameKept() async throws {
        let server = Watched(try server())
        let cache = OfflineCache(directory: dir)
        // the first launch: nothing kept, the frame is the server's, and is kept
        let first = Session(transport: server, core: Core(), cache: cache)
        let loaded = await first.loadFrame("own")
        XCTAssertTrue(loaded)
        let drawn = try XCTUnwrap(first.frameTree)
        await cache.ask { _ in }  // (what was left to be written)
        XCTAssertEqual(cache.frame("own")?.tree, drawn, "kept as it was drawn")

        // the next: the frame is there before the server is asked for it
        let second = Session(transport: server, core: Core(), cache: cache)
        var hadFrameWhenAsked: [Bool] = []
        server.asked = { hadFrameWhenAsked.append(second.frameTree != nil) }
        let again = await second.loadFrame("own")
        XCTAssertTrue(again)
        XCTAssertEqual(second.frameTree, drawn)
        XCTAssertEqual(second.frame, drawn.source)
        for _ in 0..<100 where hadFrameWhenAsked.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(hadFrameWhenAsked, [true], "the server is still asked, behind what is shown")

        // and with the server out of reach it stands, with nothing said
        let down = Flaky(server)
        down.down = true
        let third = Session(transport: down, core: Core(), cache: cache)
        let offline = await third.loadFrame("own")
        XCTAssertTrue(offline)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(third.frameTree, drawn)
        XCTAssertNil(third.notice)
    }

    func testAUIIsReadFromTheCopyWhenTheServerIsOutOfReach() async throws {
        let server = try server()
        let session = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        XCTAssertFalse(session.hasGraph, "nothing kept yet")
        let kept = await session.sync()
        XCTAssertEqual(kept, session.uis.count)
        XCTAssertGreaterThan(kept, 5)
        XCTAssertTrue(session.hasGraph)

        await session.show("own", state: ["who": "grace"])
        let online = try XCTUnwrap(session.tree)
        XCTAssertFalse(session.offline)

        server.down = true
        await session.show("own", state: ["who": "grace"])
        XCTAssertTrue(session.offline)
        XCTAssertEqual(session.tree, online, "the copy draws what the server drew")
        XCTAssertTrue(session.notice?.hasPrefix("Offline") == true)
        XCTAssertTrue(session.notice?.hasSuffix("The server is down.") == true, "and why: \(session.notice ?? "")")

        // and the loop goes on offline: a tap, a new state, the tree made again from the copy
        let ada: JSON = ["eid": 3, "type": "person", "title": "Ada Lovelace", "object": "ada", "ns": "person"]
        await session.gesture("select", on: ada)
        XCTAssertEqual(session.state["who"], "ada")
        XCTAssertTrue(session.offline)
        let region = session.tree?.root?.children.first { $0.tag == "region" }
        XCTAssertEqual(region?.children.first { $0.tag == "inspector" }?["inspecting"]?["ref"], "ada")
    }

    /// A sheet asked offline is told the document's own types, as the server is told
    /// them by the document's name (ticket:7b892900): an argument of a type only the
    /// document declares is asked for by the view that accepts its supertype.
    func testASheetAskedOfflineIsToldTheDocumentsTypes() async throws {
        let ports = """
            {:ui/title "Ports"
             :ui/types {:port {:isa :place}}
             :ui/state {:to nil}
             :ui/commands {:sail {:doc "Sail" :args [[:to :port]] :do [[:set :to :to]]}}
             :ui/layout [:stack [:button {:command [:sail] :label "Sail"}]]}
            """
        let server = try server(adding: ["ports": ports])
        let session = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        await session.sync()
        func named() async throws -> JSON {
            await session.show("ports")
            await session.run(["sail"])
            XCTAssertEqual(session.wanted?.type, "port")
            await session.nameWanted()
            let gadget = try XCTUnwrap(session.asking?.tree?.root?.children.first?["gadget"])
            session.cancelSheet()
            session.cancelWanted()
            return gadget
        }
        let online = try await named()
        XCTAssertEqual(online["class"], "option-pane", "the view that accepts a place: a menu of the places")
        server.down = true
        let offline = try await named()
        XCTAssertTrue(session.offline)
        XCTAssertEqual(offline, online, "the core, given the document, asks as the server does")
    }

    func testANewSessionReadsTheCopyKeptBefore() async throws {
        let server = try server()
        _ = await Session(transport: server, core: Core(), cache: OfflineCache(directory: dir)).sync()
        server.down = true
        let later = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        XCTAssertTrue(later.hasGraph)
        await later.refreshListing()
        XCTAssertTrue(later.offline)
        XCTAssertTrue(later.uis.contains { $0.name == "browse" })
        await later.show("browse")
        XCTAssertEqual(later.tree?.title, "Browse")
        XCTAssertNotNil(later.tree?.root)
    }
}

/// What applies, and what the server leaves out of a drawing: answered on the device
/// where it has the graph, by the server where it can be asked.
extension OfflineTests {
    func testTestedTranslatorsAreAnsweredOnTheDevice() async throws {
        let server = try server()
        let session = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        let ada: JSON = ["eid": 3, "type": "person", "title": "Ada Lovelace", "object": "ada", "ns": "person"]
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]

        await session.show("own")
        let said1 = await session.answered(for: ada)
        XCTAssertNotEqual(
            said1.hit("describe")?["doc"]?.string, "Show whom they know",
            "with no copy of the graph, a tested translator does not apply")

        await session.sync()
        await session.show("own")
        // (this server answers no such question — the tree is shown, then the copy asked)
        await session.answering?.value
        XCTAssertEqual(session.tested, ["1": ["ada": true]], "only ada knows someone")
        let said2 = await session.answered(for: ada)
        XCTAssertEqual(said2.hit("describe")?["doc"]?.string, "Show whom they know")
        let said3 = await session.answered(for: grace)
        XCTAssertNotEqual(said3.hit("describe")?["doc"]?.string, "Show whom they know")

        server.down = true
        await session.show("own")
        XCTAssertTrue(session.offline)
        XCTAssertEqual(session.tested, ["1": ["ada": true]])
        session.point(at: "sec")
        session.heading("sec", isAt: 0)
        XCTAssertEqual(session.fragment, "sec")
        XCTAssertEqual(session.reading, "sec")

        // Presenting a custom screen atomically replaces per-screen state.
        final class CustomBox {}
        weak var weakBox: CustomBox?
        do {
            let box = CustomBox()
            weakBox = box
            await session.present(PaneTree(["title": "Custom", "root": ["tag": "made", "kind": "control"]]), model: box)
            XCTAssertNil(session.name)
            XCTAssertEqual(session.state, [:])
            XCTAssertTrue(session.offline, "custom screens preserve offline status while server is unreachable")
            XCTAssertEqual(session.tested, [:], "custom screens do not inherit stale tested translators")
            XCTAssertNil(session.fragment)
            XCTAssertNil(session.reading)
            XCTAssertTrue(session.customModel(as: CustomBox.self) === box)
        }
        server.down = false
        await session.show("own")
        XCTAssertFalse(session.offline)
        XCTAssertNil(session.customModel(as: CustomBox.self))
        XCTAssertNil(weakBox, "custom screen model is released when another screen replaces it")
    }

    /// Online, the server says which tested translators apply — over the graph as it is
    /// now — and not the copy, which may be older; the copy is asked only when the
    /// server cannot be.
    func testTestedTranslatorsAreAnsweredByTheServerWhenItCanBeAsked() async throws {
        let server = Answering(try server())
        let session = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        let ada: JSON = ["eid": 3, "type": "person", "title": "Ada Lovelace", "object": "ada", "ns": "person"]
        let grace: JSON = ["eid": 4, "type": "person", "title": "Grace Hopper", "object": "grace", "ns": "person"]

        // with no copy at all (the session never synced) the server's answer is what applies
        await session.show("own")
        await session.answering?.value
        XCTAssertFalse(session.hasGraph)
        XCTAssertEqual(server.asked.last?.name, "own")
        XCTAssertTrue(server.asked.last?.objects.contains("ada") == true, "asked about the objects shown")
        XCTAssertEqual(session.tested, ["1": ["ada": true]])
        let said4 = await session.answered(for: ada)
        XCTAssertEqual(said4.hit("describe")?["doc"]?.string, "Show whom they know")

        // the server's graph has moved on from the copy: its answer stands, not the copy's
        await session.sync()
        server.answer = ["1": ["grace": true]]
        await session.show("own")
        await session.answering?.value
        XCTAssertEqual(session.tested, ["1": ["grace": true]])
        let said5 = await session.answered(for: grace)
        XCTAssertEqual(said5.hit("describe")?["doc"]?.string, "Show whom they know")
        let said6 = await session.answered(for: ada)
        XCTAssertNotEqual(said6.hit("describe")?["doc"]?.string, "Show whom they know")

        // the same UI drawn again keeps its answers until the server's come
        server.answer = ["1": ["ada": true]]
        await session.run(["clear-slot", "who"])
        XCTAssertEqual(session.tested, ["1": ["grace": true]], "not emptied while the server is asked")
        await session.answering?.value
        XCTAssertEqual(session.tested, ["1": ["ada": true]])

        // a server that refuses the question (a token that may not read the whole graph):
        // the copy answers
        server.refuses = true
        await session.show("own")
        await session.answering?.value
        XCTAssertEqual(session.tested, ["1": ["ada": true]], "the copy's answer")
    }

    /// The server is asked with the state shown, so it also answers the commands that
    /// say `:when` — over the graph as it is now; until it has, and for another state,
    /// what the tree came with stands (ticket:91b3073d).
    func testTheServerIsAskedWithTheStateAndAnswersTheCommands() async throws {
        let server = Answering(try server())
        let session = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        server.answer = ["1": ["ada": true], "commands": ["visit": true]]
        await session.show("own", state: ["who": "grace"])
        await session.answering?.value
        XCTAssertEqual(server.states.last?["who"], "grace", "the state the UI is in")
        XCTAssertEqual(session.tested, ["1": ["ada": true]], "the translators' answers, as ever")
        XCTAssertEqual(session.applying["commands"], ["visit": true], "the commands', beside them")

        // another state: the answer was of the last one, and is not kept
        server.answer = ["1": ["ada": true]]
        await session.run(["clear-slot", "who"])
        XCTAssertEqual(session.applying["commands"], session.tree?.enabledCommands, "what the tree came with")
        await session.answering?.value
        XCTAssertEqual(session.applying["commands"], session.tree?.enabledCommands, "a server that says nothing of them")

        // what is drawn disabled follows the server's answer: a command with a condition
        // the tree came without an answer for is disabled until the server says it holds
        server.conditioned = "set-slot"
        await session.show("own", state: ["who": "ada"])
        await session.answering?.value
        XCTAssertFalse(session.enabled("set-slot"), "its condition is not answered")
        server.answer = ["1": ["ada": true], "commands": ["set-slot": true]]
        await session.redraw()
        await session.answering?.value
        XCTAssertTrue(session.enabled("set-slot"), "the server said it holds: the core is asked again")
    }

    /// A tree drawn again is asked for with the tokens of the panes held, and the panes
    /// the server leaves out are put back; a pane it cannot put back, and the whole tree
    /// is asked for.
    func testADrawingAgainKeepsThePanesTheServerLeavesOut() async throws {
        let server = Keeping()
        let session = Session(transport: server, core: Core())
        await session.show("doc")
        XCTAssertEqual(server.known, [.null], "another screen: nothing of it is held")
        XCTAssertEqual(session.tree?.root?.children.map { $0["text"] }, [["one"], ["two"]])

        // drawn again: what is held is said, and what comes back left out is put back
        server.second = "TWO"
        await session.redraw()
        XCTAssertEqual(server.known.last, ["root": "r1", "root.0": "a1", "root.1": "b1"])
        XCTAssertEqual(session.tree?.root?.children.map { $0["text"] }, [["one"], ["TWO"]])
        XCTAssertEqual(session.tree?.root?.children.map { $0["token"] }, ["a1", "b2"], "the pane kept, and the new one")
        XCTAssertNil(session.notice)

        // and again: the tokens are those of the tree as it now is
        await session.redraw()
        XCTAssertEqual(server.known.last, ["root": "r2", "root.0": "a1", "root.1": "b2"])
        XCTAssertEqual(session.tree?.root?.children.map { $0["text"] }, [["one"], ["TWO"]])

        // a pane left out that is not held (a server gone wrong): the whole tree, asked for plainly
        server.lies = true
        let before = server.whole
        await session.redraw()
        XCTAssertEqual(server.whole, before + 1)
        XCTAssertEqual(session.tree?.root?.children.map { $0["text"] }, [["one"], ["TWO"]])
        XCTAssertNil(session.notice)
    }

    func testPanesLeftOutArePutBackWhereverTheyAre() throws {
        let kept: JSON = ["tag": "list", "kind": "view", "uid": "root.0.1", "token": "t", "items": [["item": "x"]]]
        let before = PaneTree(["root": ["tag": "tiles", "kind": "container", "uid": "root", "token": "a", "items": [["pane": kept]]]])
        XCTAssertEqual(before.tokens, ["root": "a", "root.0.1": "t"])
        let stub: JSON = ["uid": "root.0.1", "token": "t", "reuse": true]
        let again = PaneTree(["root": ["tag": "tiles", "kind": "container", "uid": "root", "token": "b", "items": [["pane": stub]]]])
        XCTAssertEqual(again.reusing(before)?.root?["items"]?[0]?["pane"], kept, "a pane that is not a child")
        XCTAssertNil(again.reusing(nil), "nothing to put it back from")
        let stale: JSON = ["uid": "root.0.1", "token": "other", "reuse": true]
        XCTAssertNil(PaneTree(["root": stale]).reusing(before), "held, but not that drawing of it")
        XCTAssertNil(PaneTree(["root": ["tag": "stack", "kind": "container"]]).tokens, "a tree that says no tokens")
    }

    func testTheCacheKeepsWhatItIsGiven() throws {
        let cache = OfflineCache(directory: dir)
        XCTAssertNil(cache.snapshot)
        try cache.saveSource("a/b", "{:ui/title \"x\"}")
        XCTAssertEqual(cache.source("a/b"), "{:ui/title \"x\"}")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("documents/a").path),
            "a name is a file name, never a path")
        let entries = [UIEntry(name: "n", title: "T", doc: "d"), UIEntry(name: "p", title: "Page", doc: "", isInternal: true)]
        try cache.saveListing(entries)
        XCTAssertEqual(cache.listing, entries)
        try cache.clear()
        XCTAssertNil(cache.listing)
        XCTAssertEqual(OfflineCache.forServer(URL(string: "http://127.0.0.1:8799")!).directory.lastPathComponent, "127.0.0.1_8799_")
    }

    /// Two windows copying at once: the version kept is the kept graph's, whichever was last.
    func testTheVersionKeptIsTheKeptGraphsHoweverManyCopyAtOnce() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-pairs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = OfflineCache(directory: dir)
        for _ in 0..<20 {
            await withTaskGroup(of: Void.self) { group in
                for n in 0..<6 {
                    group.addTask { try? cache.saveSnapshot("graph \(n) " + String(repeating: "x", count: n * 4000), version: "\(n)") }
                }
            }
            let version = try XCTUnwrap(cache.snapshotVersion)
            XCTAssertTrue(try XCTUnwrap(cache.snapshot).hasPrefix("graph \(version) "))
        }
    }
}

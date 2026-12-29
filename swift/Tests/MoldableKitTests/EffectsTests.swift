import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// A server that takes writes (and says what it was asked to write), and has a UI
/// `describe` beside the fixtures' own.
final class Writable: Transport, @unchecked Sendable {
    let inner: Transport
    var written: [(path: String, body: JSON)] = []
    /// The headers each write was sent with, beside it.
    var headers: [[String: String]] = []
    var refuses = false
    var drawn: [String] = []
    init(_ inner: Transport) { self.inner = inner }
    func listing() async throws -> [UIEntry] { try await inner.listing() + [UIEntry(name: "describe", title: "Describe")] }
    func panes(name: String, state: JSON) async throws -> PaneTree {
        drawn.append(name)
        if name == "describe" {
            return PaneTree([
                "title": "Describe", "state": state,
                "root": ["tag": "text", "kind": "text", "text": [.string("facts of " + (state["object"]?.string ?? "?"))]],
            ])
        }
        return try await inner.panes(name: name, state: state)
    }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }
    /// What a write is answered (an import's count).
    var answers: JSON = [:]
    var kept: [(name: String, bytes: Data)] = []
    func write(_ path: String, _ body: JSON) async throws -> JSON {
        if refuses { throw HTTPTransport.Refused(status: 400, message: "no such attribute") }
        written.append((path, body))
        headers.append([:])
        return answers
    }
    /// The outbox's requests: a write, or what is asked before the first.
    func answer(_ asked: ServerRequest) async throws -> HTTPAnswer {
        guard asked.method == "POST" else { return HTTPAnswer(status: 200, body: Data("{}".utf8)) }
        if refuses { return HTTPAnswer(status: 409, body: Data(#"{"error":"ada's :person/born is 1816, not 1815"}"#.utf8)) }
        written.append((asked.path, try JSON.parse(asked.body ?? Data())))
        headers.append(asked.headers)
        return HTTPAnswer(status: 200, body: Data(answers.serialized.utf8))
    }
    /// Run a command and wait for what the server says of what it wrote.
    @MainActor func run(_ s: Session, _ command: JSON, given: [String: JSON] = [:]) async {
        await s.run(command, given: given)
        await s.outbox.quiet()
    }
    func upload(_ path: String, _ query: [URLQueryItem], _ bytes: Data) async throws -> JSON {
        if refuses { throw HTTPTransport.Refused(status: 400, message: "not a file to import") }
        let name = query.first { $0.name == "name" }?.value ?? ""
        kept.append((path + "?" + name, bytes))
        return ["file": .string(name)]
    }
}

/// The framework's own effects a command leaves for the host, done by the session as the
/// browser's command loop does them: an object described, the graph edited, an object
/// explored.
@MainActor
final class EffectsTests: XCTestCase {
    func session() async throws -> (Session, Writable) {
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let server = Writable(LocalTransport(core: try Fixtures.core(), documents: docs))
        let s = Session(transport: server, core: try Fixtures.core())
        await s.refreshListing()
        return (s, server)
    }

    func testTheGraphIsEditedThroughTheServerAndWhatIsShownDrawnAgain() async throws {
        let (s, server) = try await session()
        await s.show("own")
        server.drawn = []

        // a row's push-button: the attribute taken away
        await server.run(s, ["schema-remove", .value("person/name")])
        XCTAssertEqual(server.written.last?.path, "/api/schema")
        XCTAssertEqual(server.written.last?.body, ["remove": "person/name"])
        XCTAssertEqual(server.drawn, ["own"], "drawn again over the graph as it now is")
        XCTAssertNil(s.notice)

        // a form's button sends its fields as JSON text, as the browser's does
        await server.run(s, ["schema-set", .value(#"{"ident":"person/age","type":"long"}"#)])
        XCTAssertEqual(server.written.last?.body, ["set": ["ident": "person/age", "type": "long"]])
        await server.run(s, ["schema-declare", .value(#"{"kind":"book"}"#)])
        XCTAssertEqual(server.written.last?.body, ["declare": ["kind": "book"]])

        await server.run(s, ["fact-assert", .value("ada"), .value(#"{"attr":"person/age","value":"36"}"#)])
        XCTAssertEqual(server.written.last?.path, "/api/facts")
        XCTAssertEqual(server.written.last?.body, ["assert": ["ref": "ada", "attr": "person/age", "value": "36"]])
        await server.run(s, ["fact-retract", .value("ada"), .value("person/age"), .value("36")])
        XCTAssertEqual(server.written.last?.body, ["retract": ["ref": "ada", "attr": "person/age", "json": "36"]])

        // a server that refuses says why, and nothing is drawn again
        server.refuses = true
        server.drawn = []
        await server.run(s, ["schema-remove", .value("nothing")])
        XCTAssertEqual(s.outboxNote?["text"], "1 was not made: kept as a draft")
        XCTAssertTrue(s.notice?.contains("take the attribute nothing away") == true, s.notice ?? "nothing said")
        XCTAssertEqual(server.drawn, [])
    }

    /// A view's change (ticket 0a13abf5): posted as the browser posts it, the object its
    /// scope — a header, never a token or an entity in the body — and what is shown drawn
    /// again; a refusal is said and the change kept as a draft, and nothing drawn.
    func testAChangeIsPostedScopedToItsObjectAndARefusalSaid() async throws {
        let (s, server) = try await session()
        await s.show("own")
        server.drawn = []
        let ada: JSON = ["eid": 3, "type": "person", "title": "Ada Lovelace", "object": "ada", "ns": "person"]
        await server.run(s, ["change", "object", .value(":person/born"), .value("1815"), .value("1816")], given: ["object": ada])
        XCTAssertNil(s.asking, "nothing lacked: nothing asked")
        XCTAssertEqual(server.written.last?.path, "/api/change")
        XCTAssertEqual(server.written.last?.body, ["attr": ":person/born", "old": "1815", "new": "1816"])
        XCTAssertEqual(server.headers.last?["Moldable-Scope"], "ada")
        XCTAssertNotNil(server.headers.last?["Write-Id"])
        XCTAssertEqual(server.drawn, ["own"], "drawn again over the graph as it now is")
        XCTAssertNil(s.notice)

        server.refuses = true
        server.drawn = []
        let before = server.written.count
        await server.run(s, ["change", "object", .value(":person/born"), .value("1815"), .value("1817")], given: ["object": ada])
        XCTAssertEqual(server.written.count, before)
        XCTAssertTrue(s.notice?.contains("ada's :person/born is 1816, not 1815") == true, s.notice ?? "nothing said")
        XCTAssertEqual(server.drawn, [])
    }

    /// Over HTTP (and so over Iroh, whose exchange carries the same requests) the scope
    /// is a header of the request, the token the transport's own Bearer.
    func testAChangeTravelsWithItsScopeHeader() async throws {
        // (an exchange that writes each request as bytes, as Iroh's carrier does)
        let exchange = RecordingExchange { _ in (200, Data(#"{"ref":"ada"}"#.utf8)) }
        let http = HTTPTransport(base: URL(string: "http://wiki.test/")!, token: "tok", exchange: exchange)
        _ = try await http.write(
            "/api/change", ["attr": ":person/born", "old": "1815", "new": "1816"],
            headers: ["Moldable-Scope": "ada", "Authorization": "Bearer other"])
        let r = try XCTUnwrap(exchange.requests.last)
        XCTAssertTrue(String(decoding: HTTP1.encode(r), as: UTF8.self).contains("Moldable-Scope: ada\r\n"))
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.url?.path, "/api/change")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Moldable-Scope"), "ada")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer tok", "the transport's token, never one asked for")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(try JSON.parse(r.httpBody ?? Data()), ["attr": ":person/born", "old": "1815", "new": "1816"])
        // a transport with no server refuses, rather than write without the scope
        let local = LocalTransport(core: try Fixtures.core(), documents: [:])
        do {
            _ = try await local.write("/api/change", [:], headers: ["Moldable-Scope": "ada"])
            XCTFail("written with nowhere to write")
        } catch is NotWritable {}
    }

    func testAnObjectIsDescribedOverWhatIsShown() async throws {
        let (s, _) = try await session()
        await s.show("own")
        let before = s.tree
        let ada: JSON = ["eid": 3, "type": "person", "title": "Ada Lovelace", "object": "ada", "ns": "person"]
        await s.run(["describe", "object"], given: ["object": ada])
        XCTAssertEqual(s.described?.object, "ada")
        XCTAssertEqual(s.described?.title, "Ada Lovelace")
        XCTAssertEqual(s.described?.tree.root?["text"], ["facts of ada"])
        XCTAssertEqual(s.tree, before, "what is shown stays as it is")
        XCTAssertEqual(s.name, "own")
        XCTAssertNil(s.notice)
        // the sheet it is shown in draws
        let sheet = Text("x").modifier(Describing(session: s, manager: .standard()))
        XCTAssertNotNil(ImageRenderer(content: sheet).nsImage)
    }

    func testAnObjectIsExploredWhereTheRouteTableSays() async throws {
        let (s, _) = try await session()
        await s.show("own")
        let ada: JSON = ["eid": 3, "type": "person", "title": "Ada Lovelace", "object": "ada", "ns": "person"]
        // with no frame there is nowhere to explore it: said, not done
        await s.run(["explore", "object"], given: ["object": ada])
        XCTAssertEqual(s.notice, "not done here yet: moldable/explore Ada Lovelace")

        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/graph" "show-graph"] ["/ui/{name*}" "show-ui"]]}]}
            """
        var explored: [String] = []
        s.handle("show-graph") { session, _ in
            explored.append(session.query["ent"] ?? "?"); return true
        }
        await s.run(["explore", "object"], given: ["object": ada])
        XCTAssertEqual(explored, ["ada"], "followed as an address, through the routes")
        XCTAssertNil(s.notice)
    }

    func testAFillingStackSharesItsHeightAmongItsRows() throws {
        // two rows, the second with twice the share, and a line of text that keeps its height
        let h = FillColumn.heights(shares: [1, nil, 2], own: [0, 30, 0], total: 30 + 2 * 14 + 300, spacing: 14)
        XCTAssertEqual(h, [100, 30, 200])
        XCTAssertEqual(
            FillColumn.heights(shares: [1, nil], own: [0, 500], total: 200, spacing: 14), [0, 500],
            "what is not a row is never cut: a row gets what is left, and no less than nothing")

        let row: JSON = [
            "tag": "row", "kind": "container", "ratio": [1, 1], "min": ["length": "13rem", "amount": "13", "unit": "rem"],
            "children": [["tag": "text"], ["tag": "text"]],
        ]
        let grown: JSON = ["tag": "row", "kind": "container", "grow": 2, "ratio": [1], "children": [["tag": "text"]]]
        XCTAssertEqual(FillPane.share(row), 1, "a row with no :grow has one share")
        XCTAssertEqual(FillPane.share(grown), 2)
        XCTAssertNil(FillPane.share(["tag": "text", "kind": "text"]), "what is not a row keeps its own height")
        let pane: JSON = ["tag": "stack", "kind": "container", "fill": true, "children": [row, grown]]
        XCTAssertTrue(FillPane.roomy(pane, width: 900))
        XCTAssertFalse(FillPane.roomy(pane, width: 390), "a phone: a row that names a least width wraps, nothing filled")
    }

    func testAFillingStackDraws() async throws {
        let (s, _) = try await session()
        let pane: JSON = [
            "tag": "stack", "kind": "container", "fill": true,
            "children": [
                ["tag": "text", "kind": "text", "text": ["above"]],
                [
                    "tag": "row", "kind": "container", "ratio": [1, 2], "align": "top",
                    "children": [["tag": "text", "kind": "text", "text": ["left"]], ["tag": "text", "kind": "text", "text": ["right"]]],
                ],
                [
                    "tag": "row", "kind": "container", "ratio": [1], "align": "top", "grow": 2,
                    "children": [["tag": "text", "kind": "text", "text": ["under"]]],
                ],
            ],
        ]
        let ctx = PaneContext(session: s, manager: .standard())
        for width in [900.0, 390.0] {
            let view = ScrollView { ctx.draw(pane) }.frame(width: width, height: 600)
            XCTAssertNotNil(ImageRenderer(content: view).nsImage, "at \(width)")
        }
    }
}

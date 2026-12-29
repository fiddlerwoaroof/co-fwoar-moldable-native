import XCTest

@testable import MoldableCore

/// A server that takes writes as the wiki's does (libs/moldable-native/README.md, "Writes,
/// kept while the server is away"), reached through a carrier that fails when it is told to:
/// it compares a change with what it holds, remembers every id it answered for good, and
/// refuses a write that names a pairing no longer in force.
final class Writing: HTTPExchange, @unchecked Sendable {
    private let lock = NSLock()
    private let inputs: JSON

    /// Whether anything gets through; and how many answers to writes are lost on the way back.
    var up = true
    var loses = 0
    /// The pairing in force (nil: the server names none), and whether the device may write.
    var pairing: String? = "p1"
    var admits = true
    /// What the server holds of each object's attributes, and what became of each id.
    var holds = ["ada :object/title": "Ada Lovelace", "grace :object/title": "Grace Hopper"]
    private var answered: [String: (Int, String, JSON)] = [:]
    /// What was asked, in order: a write by its new value, anything else by its path.
    private(set) var asked: [String] = []
    private(set) var writes: [(id: String, pairing: String?, value: String)] = []
    private(set) var applied: [String] = []
    /// What the copy's catching up is answered: its kind, its body, whether the graph is behind.
    var graph: (kind: String, body: String, behind: Bool) = ("same", "{}", false)
    /// The one request whose answer is held back, by its path, until `release`.
    var holding: String?
    private var held: CheckedContinuation<Void, Never>?

    init(_ inputs: JSON) { self.inputs = inputs }

    func release() {
        lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { held = nil }
            return held
        }?.resume()
    }
    var isHolding: Bool { lock.withLock { held != nil } }

    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let answer = try await respond(request)
        return (answer.status, answer.body)
    }

    func respond(_ request: URLRequest) async throws -> HTTPAnswer {
        let (answer, waits) = try lock.withLock { () -> (HTTPAnswer, Bool) in
            let path = request.url?.path ?? ""
            guard up else { throw URLError(.cannotConnectToHost) }
            let answer = try path == "/api/change" ? change(request) : read(path)
            defer { if holding == path { holding = nil } }
            return (answer, holding == path)
        }
        if waits { await withCheckedContinuation { c in lock.withLock { held = c } } }
        return answer
    }

    private func answer(_ status: Int, _ body: JSON, _ headers: [String: String] = [:]) -> HTTPAnswer {
        var headers = headers
        headers["write-pairing"] = pairing
        return HTTPAnswer(status: status, headers: headers, body: Data(body.serialized.utf8))
    }

    private func read(_ path: String) -> HTTPAnswer {
        asked.append(path)
        switch path {
        case "/api/session": return admits ? answer(200, ["ops": []]) : answer(401, ["error": "not paired"])
        case "/api/sync" where graph.kind == "none": return answer(404, ["error": "no such route"])
        case "/graph.json":
            var out = answer(200, [:])
            out.body = Data(graph.body.utf8)
            return out
        case "/api/sync":
            var headers = ["graph-sync": graph.kind, "graph-mark": "\"v2\""]
            if graph.behind { headers["graph-behind"] = "1" }
            var out = answer(200, [:], headers)
            out.body = Data(graph.body.utf8)
            return out
        case "/api/ui":
            let docs = inputs["documents"]?.array ?? []
            var sources: [String: JSON] = [:]
            for d in docs { if let name = d["name"]?.string { sources[name] = d["source"] } }
            return answer(
                200,
                [
                    "uis": .array(docs.map { ["name": $0["name"] ?? "", "title": $0["name"] ?? ""] }),
                    "library": inputs["library"] ?? [:], "sources": .object(sources),
                ])
        // (it draws nothing: what is shown is the copy's)
        default: return answer(500, ["error": "no such thing here"])
        }
    }

    private func change(_ request: URLRequest) throws -> HTTPAnswer {
        let body = try JSON.parse(request.httpBody ?? Data())
        let id = request.value(forHTTPHeaderField: "Write-Id") ?? ""
        let named = request.value(forHTTPHeaderField: "Write-Pairing")
        let key = (request.value(forHTTPHeaderField: "Moldable-Scope") ?? "") + " " + (body["attr"]?.string ?? "")
        let new = body["new"]?.string ?? ""
        asked.append(new)
        writes.append((id, named, new))
        let out: (Int, String, JSON)
        if let before = answered[id] {
            out = before
        } else if !admits || (named != nil && named != pairing) {
            out = (401, "refused", ["error": "not paired"])
        } else {
            if holds[key] == body["old"]?.string {
                holds[key] = new
                applied.append(new)
                out = (200, "applied", [:])
            } else {
                out = (409, "conflict", ["error": "it holds another", "current": holds[key].map(JSON.string) ?? .null])
            }
            answered[id] = out
        }
        if loses > 0 {
            loses -= 1
            throw URLError(.networkConnectionLost)
        }
        return answer(out.0, out.2, ["write-outcome": out.1])
    }
}

/// Writes made on the device, the server there or not: kept before anything else, shown as
/// waiting, sent when it is back, once each, and never lost without its being said.
@MainActor
final class OutboxTests: XCTestCase {
    private var dir: URL!
    private var server: Writing!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-outbox-\(UUID().uuidString)")
        let inputs = try Fixtures.inputs
        server = Writing(inputs)
        // the copy as a sync left it
        let cache = OfflineCache(directory: dir)
        try cache.saveSnapshot(try XCTUnwrap(inputs["snapshot"]).serialized, version: "\"v1\"")
        try cache.saveLibrary((inputs["library"]?.object ?? [:]).compactMapValues(\.string))
        for d in try Fixtures.documents() { try cache.saveSource(d.name, d.source) }
    }
    override func tearDown() async throws {
        Outbox.forgetOpen()
        try? FileManager.default.removeItem(at: dir)
    }

    /// A session of an application just started, over what is kept; `quick`: what waits is
    /// tried again at once, else only when something says to.
    private func session(quick: Bool = false) async -> Session {
        let http = HTTPTransport(base: URL(string: "http://wiki.test")!, exchange: server)
        let s = Session(transport: http, core: Core(), cache: OfflineCache(directory: dir))
        s.outbox.retry = quick ? (.milliseconds(5), .milliseconds(5)) : (.seconds(600), .seconds(600))
        s.outbox.rebuild = (.seconds(600), .seconds(600))
        await s.outbox.begin()
        await s.outbox.quiet()
        return s
    }

    @discardableResult
    private func rename(_ s: Session, _ old: String, _ new: String, of who: String = "ada") async -> Bool {
        await s.perform(["change", .string(who), .string(":object/title"), .string(old), .string(new)])
    }

    private func said(_ s: Session) -> String { s.tree?.root?.serialized ?? "" }

    private func kept() throws -> JSON {
        try JSON.parse(try XCTUnwrap(OfflineCache(directory: dir).kept("outbox", "writes.json"), "nothing was kept"))
    }

    // MARK: Kept, shown, sent

    func testAWriteMadeOfflineIsKeptAndShownAndGoesWhenTheServerIsBackThoughTheAppWasEnded() async throws {
        server.up = false
        var s: Session? = await session()
        await s?.show("own")
        let first = await rename(s!, "Ada Lovelace", "Ada Byron")
        let second = await rename(s!, "Grace Hopper", "Grace Murray", of: "grace")
        let third = await rename(s!, "Ada Byron", "Ada King")
        XCTAssertTrue(first && second && third, "each done, nothing waited for")
        await s!.outbox.quiet()
        XCTAssertEqual(s!.outboxNote?["text"], "3 changes wait to be sent")
        XCTAssertEqual(s!.outboxNote?["command"], ["show-outbox"])
        XCTAssertTrue(said(s!).contains("Ada King"), "shown over the copy")
        XCTAssertTrue(said(s!).contains(#""unsent":true"#), "and marked as waiting")
        XCTAssertFalse(try XCTUnwrap(OfflineCache(directory: dir).snapshot).contains("Ada King"), "the copy as the server sent it")
        XCTAssertEqual(try kept()["queue"]?.array?.count, 3)
        XCTAssertEqual(server.asked, [])

        // the application ended, and begun again with the server still away
        s = nil
        Outbox.forgetOpen()
        s = await session()
        XCTAssertEqual(s!.outboxNote?["text"], "3 changes wait to be sent")
        await s!.show("own")
        XCTAssertTrue(said(s!).contains("Ada King"))

        // the server back: any answer says so, and what waits goes, the oldest first
        server.up = true
        await s!.refreshListing()
        try await until { self.server.applied.count == 3 }
        await s!.outbox.quiet()
        XCTAssertEqual(server.applied, ["Ada Byron", "Grace Murray", "Ada King"])
        XCTAssertEqual(server.writes.map(\.pairing), ["p1", "p1", "p1"], "each naming the pairing it went under")
        XCTAssertEqual(Set(server.writes.map(\.id)).count, 3)
        XCTAssertNil(s!.outboxNote)
        XCTAssertEqual(try kept()["queue"], [])
    }

    func testAnAnswerLostIsAskedForAgainUnderTheSameIdAndAppliedOnce() async throws {
        let s = await session(quick: true)
        server.loses = 2
        await rename(s, "Ada Lovelace", "Ada Byron")
        try await until { self.server.writes.count == 3 }
        await s.outbox.quiet()
        XCTAssertEqual(server.applied, ["Ada Byron"], "once")
        XCTAssertEqual(Set(server.writes.map(\.id)).count, 1)
        XCTAssertNil(s.outboxNote)
        XCTAssertEqual(server.asked.first, "/api/session", "the pairing's name is asked for before the first write")
    }

    func testAWriteThatCannotBeKeptIsNotDoneAndIsSaid() async throws {
        let s = await session()
        try Data().write(to: dir.appendingPathComponent("kept"))  // (a file where the directory would be)
        let done = await rename(s, "Ada Lovelace", "Ada Byron")
        await s.outbox.quiet()
        XCTAssertFalse(done)
        XCTAssertTrue(s.notice?.contains("Not kept on this device") == true, s.notice ?? "nothing said")
        XCTAssertEqual(server.writes.count, 0, "nothing sent that is not kept")
    }

    func testWhatIsKeptAndCannotBeReadIsNeverWrittenOver() async throws {
        server.up = false
        await rename(await session(), "Ada Lovelace", "Ada Byron")
        Outbox.forgetOpen()
        let (file, aside) = (dir.appendingPathComponent("kept/outbox/writes.json"), dir.appendingPathComponent("aside"))
        try FileManager.default.moveItem(at: file, to: aside)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)  // (there, and no file)
        let s = await session()
        let done = await rename(s, "Grace Hopper", "Grace Murray", of: "grace")
        XCTAssertFalse(done)
        XCTAssertTrue(s.notice?.contains("can't be read now") == true, s.notice ?? "nothing said")
        // read again once it can be
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: aside, to: file)
        await rename(s, "Grace Hopper", "Grace Murray", of: "grace")
        XCTAssertEqual(try kept()["queue"]?.array?.count, 2)
    }

    func testADamagedOutboxIsSetAsideAndSaid() async throws {
        let cache = OfflineCache(directory: dir)
        try cache.keep("outbox", "writes.json", "{\"queue\": [{\"id\"")
        server.up = false
        let s = await session()
        XCTAssertTrue(s.notice?.contains("set aside") == true, s.notice ?? "nothing said")
        await rename(s, "Ada Lovelace", "Ada Byron")
        XCTAssertEqual(cache.kept("outbox", "writes-damaged.json"), "{\"queue\": [{\"id\"", "as it was")
        XCTAssertEqual(try kept()["queue"]?.array?.count, 1)
    }

    func testTwoWindowsOfOneServerHaveOneOutbox() async throws {
        server.up = false
        let (a, b) = (await session(), await session())
        await rename(a, "Ada Lovelace", "Ada Byron")
        await rename(b, "Grace Hopper", "Grace Murray", of: "grace")
        XCTAssertEqual(try kept()["queue"]?.array?.count, 2, "neither keeps over the other's")
        XCTAssertEqual(a.outboxNote, b.outboxNote)
    }

    // MARK: What the server does not take

    func testAConflictIsKeptAsADraftAndMadeAgainOverWhatTheServerHolds() async throws {
        let s = await session()
        await s.show("own")
        server.holds["ada :object/title"] = "Ada, Countess"
        await rename(s, "Ada Lovelace", "Ada Byron")
        await s.outbox.quiet()
        XCTAssertEqual(server.applied, [])
        XCTAssertEqual(s.outboxNote?["text"], "1 was not made: kept as a draft")
        XCTAssertFalse(said(s).contains(#""unsent":true"#), "nothing waits")
        let draft = try XCTUnwrap(try kept()["drafts"]?[0])
        XCTAssertEqual(draft["outcome"], "conflict")
        XCTAssertEqual(draft["current"], "Ada, Countess", "with what the server holds")

        let again = await s.perform(["outbox-redo", draft["id"]!])
        await s.outbox.quiet()
        XCTAssertTrue(again)
        XCTAssertEqual(server.applied, ["Ada Byron"], "over what it holds")
        XCTAssertNotEqual(server.writes.last?.id, draft["id"]?.string, "another write")
        XCTAssertNil(s.outboxNote)
    }

    func testAConflictIsSettledWithWhatTheServerHolds() async throws {
        let s = await session()
        server.holds["ada :object/title"] = "Ada Lovelace of London"
        await rename(s, "Ada Lovelace", "Ada King Lovelace")
        await s.outbox.quiet()
        await s.show("outbox")
        XCTAssertTrue(said(s).contains("Both changes fit together."), "both are shown")
        let draft = try XCTUnwrap(try kept()["drafts"]?[0])
        let sent = await s.perform(["outbox-settle", draft["id"]!, "Ada King Lovelace of London"])
        await s.outbox.quiet()
        XCTAssertTrue(sent)
        XCTAssertEqual(server.applied, ["Ada King Lovelace of London"], "both, in one write")
        XCTAssertEqual(try kept()["drafts"], [])
    }

    func testARefusalIsKeptAsADraftUntilItIsLetGoOf() async throws {
        let s = await session()
        await rename(s, "Ada Lovelace", "Ada Byron")
        await s.outbox.quiet()
        server.admits = false
        await rename(s, "Ada Byron", "Ada King")
        await s.outbox.quiet()
        XCTAssertEqual(server.applied, ["Ada Byron"])
        let draft = try XCTUnwrap(try kept()["drafts"]?[0])
        XCTAssertEqual(draft["outcome"], "refused")
        XCTAssertNotNil(s.notice, "it is said")
        await s.perform(["outbox-discard", draft["id"]!])
        XCTAssertEqual(try kept()["drafts"], [])
        XCTAssertNil(s.outboxNote)
    }

    func testTheUIOfWhatWaitsIsDrawnAndAnsweredForByTheDevice() async throws {
        server.up = false
        let s = await session()
        await s.show("own")
        await rename(s, "Ada Lovelace", "Ada Byron")
        await s.show("outbox")
        XCTAssertTrue(try XCTUnwrap(s.tree).isTheDevices)
        XCTAssertTrue(said(s).contains("change :object/title of ada"), "what waits is listed")
    }

    // MARK: Pairings

    func testAWriteRefusedUnderAPairingSinceEndedGoesAgainUnderTheNextOne() async throws {
        let s = await session(quick: true)
        await rename(s, "Ada Lovelace", "Ada Byron")
        await s.outbox.quiet()
        // what the device may do is changed: another pairing, and the device not told
        server.pairing = "p2"
        await rename(s, "Ada Byron", "Ada King")
        try await until { self.server.applied.count == 2 }
        await s.outbox.quiet()
        XCTAssertEqual(server.writes.map(\.pairing), ["p1", "p1", "p2"])
        XCTAssertEqual(server.writes[1].id, server.writes[2].id)
        XCTAssertNil(s.outboxNote, "no draft of it")
    }

    func testPairedAgainTheNameIsAskedForBeforeTheNextWrite() async throws {
        let s = await session()
        await rename(s, "Ada Lovelace", "Ada Byron")
        await s.outbox.quiet()
        server.pairing = "p2"
        await Outbox.pairedAgain(OfflineCache(directory: dir))
        await rename(s, "Ada Byron", "Ada King")
        await s.outbox.quiet()
        XCTAssertEqual(server.writes.map(\.pairing), ["p1", "p2"], "nothing refused under the pairing that ended")
        XCTAssertEqual(server.asked.filter { $0 == "/api/session" }.count, 2)
    }

    func testAnAnswerThatComesLateUnderAFormerPairingIsNotHeard() async throws {
        let s = await session(quick: true)
        await rename(s, "Ada Lovelace", "Ada Byron")
        await s.outbox.quiet()
        // asked under the first pairing, its answer held up on the way
        server.pairing = "p-between"
        server.holding = "/api/ui"
        let late = Task { try? await s.transport.library() }
        try await until { self.server.isHolding }
        // paired again meanwhile, which a write is refused by, and goes again
        server.pairing = "p2"
        await rename(s, "Ada Byron", "Ada King")
        try await until { self.server.applied.count == 2 }
        await s.outbox.quiet()
        server.release()
        _ = await late.value
        try await until { s.outbox.said.withLock { $0.heard } == Outbox.Heard(name: "p-between", under: 0) }
        await rename(s, "Ada King", "Ada Lovelace")
        await s.outbox.quiet()
        XCTAssertEqual(server.writes.map(\.pairing), ["p1", "p1", "p2", "p2"], "the pairing in force, not the late answer's")
        XCTAssertEqual(server.applied, ["Ada Byron", "Ada King", "Ada Lovelace"])
        XCTAssertNil(s.outboxNote)
    }

    // MARK: The copy

    func testTheCopyIsNotBroughtAlongWhileAWriteWaits() async throws {
        server.up = false
        let s = await session()
        await rename(s, "Ada Lovelace", "Ada Byron")
        await s.outbox.quiet()
        server.up = true
        server.loses = .max  // (the write goes, again with each answer heard, and stays unanswered)
        await s.sync(quietly: true)
        await s.outbox.quiet()
        XCTAssertFalse(server.asked.contains("/api/sync"), "\(server.asked)")
        XCTAssertFalse(server.asked.contains("/graph.json"), "nor taken whole")
        server.loses = 0
        await s.outbox.sendAgain()
        await s.outbox.quiet()
        XCTAssertEqual(server.asked.last, "/api/sync", "answered, the copy is brought along")
        XCTAssertEqual(server.applied, ["Ada Byron"])
    }

    func testAnAppliedChangeStaysLaidOverACopyMadeBeforeTheServerBuiltItsGraph() async throws {
        let s = await session()
        await s.show("own")
        server.graph.behind = true
        await rename(s, "Ada Lovelace", "Ada Byron")
        await s.outbox.quiet()
        XCTAssertEqual(server.applied, ["Ada Byron"])
        XCTAssertTrue(server.asked.contains("/api/sync"))
        XCTAssertEqual(s.outbox.said.withLock { $0.settled.array?.count }, 1, "the copy has not it yet")
        await s.redraw()
        XCTAssertTrue(said(s).contains("Ada Byron"), "still shown")

        // the server's graph built: the copy has it, and nothing is laid over it
        let built = try XCTUnwrap(try Fixtures.inputs["snapshot"]).serialized.replacingOccurrences(of: "Ada Lovelace", with: "Ada Byron")
        server.graph = ("whole", built, false)
        await s.bringAlong()
        XCTAssertEqual(s.outbox.said.withLock { $0.settled }, [])
        XCTAssertEqual(try kept()["settled"], [])
        await s.redraw()
        XCTAssertTrue(said(s).contains("Ada Byron"), "now the copy's own")
    }

    func testAWholeCopyOfAServerThatSyncsNotHasTheAppliedChange() async throws {
        let s = await session()
        await s.show("own")
        server.graph.behind = true
        await rename(s, "Ada Lovelace", "Ada Byron")
        await s.outbox.quiet()
        let built = try XCTUnwrap(try Fixtures.inputs["snapshot"]).serialized.replacingOccurrences(of: "Ada Lovelace", with: "Ada Byron")
        server.graph = ("none", built, false)
        await s.sync()
        XCTAssertEqual(s.outbox.said.withLock { $0.settled }, [], "nothing laid over it any more")
        await s.redraw()
        XCTAssertTrue(said(s).contains("Ada Byron"))
    }

    private func until(_ holds: @escaping @MainActor () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("it never came to it", line: line)
    }
}

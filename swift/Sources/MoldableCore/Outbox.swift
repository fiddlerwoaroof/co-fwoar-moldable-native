import Foundation
import Observation
import os

// The writes made on this device, kept until the server has answered them
// (co.fwoar.moldable.outbox; ../README.md, "Writes, kept while the server is away"). What is
// queued, in what order it goes, under which pairing, when it goes again and what a refusal
// becomes are the core's (`Core.outboxStep`): this holds the text the core answers as the
// outbox, keeps it on the device before anything else is done, carries the requests the core
// says and hands back what came of each.

/// One server's outbox. There is one for the directory a copy is kept in, whichever window's
/// session steps it: two holding one file each would keep over the other's writes.
@MainActor
@Observable
public final class Outbox {
    /// What waits, or is kept as a draft, said in a line, with the command that shows it
    /// ({"text" "command" "label"}): nil where there is nothing to say.
    public private(set) var note: JSON?

    /// What the core last said of the outbox, read off the main thread too: by a core as it
    /// draws (`text`), and by the carrier as a request leaves (`pairing`).
    struct Said: Sendable {
        /// The outbox as the core answered it: nil before anything was in it.
        var text: String?
        var holds = false
        var settled: JSON = []
        var pairing: Double = 0
        /// The name of a pairing last handed to the core, and the pairing it was heard under.
        var heard: Heard?
        /// A write waits to be sent again.
        var waits = false
    }
    struct Heard: Sendable, Equatable {
        let name: String
        let under: Double
    }
    @ObservationIgnored let said = OSAllocatedUnfairLock(initialState: Said())

    /// The core asked and the transport written to: a session's, held by a request until its
    /// answer has been handed back, though its window has closed.
    struct Carrier: Sendable {
        let room: CoreRoom
        let transport: any Transport
    }

    private struct Held {
        weak var session: Session?
        /// The UI it showed when it made a write.
        var showing: String?
    }

    @ObservationIgnored private let cache: OfflineCache?
    @ObservationIgnored private let turns = Turns()
    @ObservationIgnored private var loaded = false
    /// The sessions of this outbox, the latest last; and which of them made which write.
    @ObservationIgnored private var sessions: [Held] = []
    @ObservationIgnored private var makers: [String: Held] = [:]
    /// How long a write not answered waits before it is sent again, with nothing meanwhile to
    /// say that the server is there: as long as a read does (`Reachability`).
    @ObservationIgnored var retry: (first: Duration, most: Duration) = (Reachability.first, Reachability.longest)
    @ObservationIgnored private var wait: Duration?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    /// The requests on their way (a test waits for them).
    @ObservationIgnored private(set) var carrying: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var carried = 0

    init(cache: OfflineCache?) { self.cache = cache }

    private struct Open {
        weak var outbox: Outbox?
    }
    private static var open: [String: Open] = [:]

    /// The outbox of what `cache` keeps: the one there is, where a session has it. With no
    /// cache it is the session's own, and lasts as long.
    static func of(_ cache: OfflineCache?) -> Outbox {
        guard let cache else { return Outbox(cache: nil) }
        let key = cache.directory.standardizedFileURL.path
        if let there = open[key]?.outbox { return there }
        let made = Outbox(cache: cache)
        open = open.filter { $0.value.outbox != nil }
        open[key] = Open(outbox: made)
        return made
    }

    /// As if the application had ended: whoever asks next begins from what was kept (tests).
    static func forgetOpen() { open = [:] }

    /// This device was just paired again with the server `cache` holds a copy of: what waits
    /// is sent under the pairing's name once it is asked for, not refused first under the
    /// last one's. (With no session of that server open there is nothing to say: the server's
    /// refusal of the name kept tells the next.)
    public static func pairedAgain(_ cache: OfflineCache) async {
        guard let outbox = open[cache.directory.standardizedFileURL.path]?.outbox, let session = outbox.live.last else { return }
        await outbox.step(["op": "paired"], by: session.carrier)
    }

    // MARK: The sessions

    func join(_ session: Session) {
        sessions = sessions.filter { $0.session != nil } + [Held(session: session)]
        (session.transport as? HTTPTransport)?.backoff?.whenBack { [weak self] in
            Task { @MainActor in await self?.sendAgain() }
        }
    }

    private var live: [Session] { sessions.compactMap(\.session) }

    /// Begin: what was kept is taken up, and what waits is sent.
    func begin() async {
        guard let session = live.last else { return }
        await load(session.carrier)
        if said.withLock({ $0.holds }) { await sendAgain() }
    }

    /// Ask for the oldest write to be sent now: the server may be there again.
    func sendAgain() async {
        wait = nil
        await send()
    }

    private func send() async {
        waiting?.cancel()
        waiting = nil
        guard let session = live.last else { return }
        await step(["op": "send"], by: session.carrier)
    }

    /// How long after a copy brought along from a graph still being built it is brought along
    /// again; twice as long each time that is said again.
    @ObservationIgnored var rebuild: (first: Duration, most: Duration) = (.seconds(2), .seconds(60))
    @ObservationIgnored private var rebuilding: Duration?
    @ObservationIgnored private var bringing: Task<Void, Never>?

    func bringAgain() {
        let now = rebuilding ?? rebuild.first
        rebuilding = min(now * 2, rebuild.most)
        bringing?.cancel()
        bringing = Task { [weak self] in
            try? await Task.sleep(for: now)
            guard !Task.isCancelled else { return }
            self?.bringing = nil
            await self?.live.last?.bringAlong()
        }
    }

    func brought() { rebuilding = nil }

    // MARK: A step

    /// What was kept, taken up once: whatever is drawn from the copy is drawn after it.
    func load(_ carrier: Carrier) async {
        guard !loaded else { return }
        await turns.take { await self.takeUp(carrier) }
    }

    /// (In a turn.)
    private func takeUp(_ carrier: Carrier) async {
        guard !loaded else { return }
        let kept = await cache?.ask { $0.kept(Outbox.kind, Outbox.key) } ?? nil
        guard let kept else {
            // (what is there and cannot be read now is tried again, never taken for nothing)
            loaded = await cache?.ask { $0.hasKept(Outbox.kind, Outbox.key) } != true
            return
        }
        let read = try? JSON.parse(Data(kept.utf8))
        if read?.object == nil {
            // (damaged: set aside as it is before anything is kept in its place, and said)
            guard (try? await cache?.ask { try $0.keep(Outbox.kind, Outbox.aside, kept) }) != nil else { return }
        }
        guard
            let out = try? await carrier.room.ask({ try $0.outboxStep(nil, ["op": "load", "kept": read ?? .null, "c": "device"]) })
        else { return }
        loaded = true
        hold(out)
        if read?.object == nil {
            tell("The changes waiting on this device could not be read. They are set aside in \(Outbox.kind)/\(Outbox.aside).", nil)
        }
    }

    nonisolated static let kind = "outbox"
    nonisolated static let key = "writes.json"
    nonisolated static let aside = "writes-damaged.json"

    private func hold(_ out: JSON) {
        said.withLock {
            $0.text = out["state"]?.serialized
            $0.holds = out["holds"]?.bool == true
            $0.settled = out["settled"] ?? []
            $0.pairing = out["state"]?["pairing"]?.number ?? 0
            $0.waits = out["state"]?["waits"]?.bool == true
        }
        let next = out["note"].flatMap { $0.isNull ? nil : $0 }
        if note != next { note = next }
    }

    /// One step taken by the core, after those before it: kept on the device, then held, then
    /// what it says done -> its answer, or nil where it was not taken (said). `maker`: whose
    /// own act it is, which is shown it — and which, where it cannot be kept, was not done.
    @discardableResult
    func step(_ step: JSON, by carrier: Carrier, for maker: Session? = nil) async -> JSON? {
        let out = await turns.take { () -> JSON? in
            await self.takeUp(carrier)
            // (a step over nothing would be kept over the writes that are there)
            guard self.loaded else {
                self.tell("Not done: the changes kept on this device can't be read now.", maker)
                return nil
            }
            let held = self.said.withLock { $0.text }
            let out: JSON
            do { out = try await carrier.room.ask { try $0.outboxStep(held, step) } } catch {
                self.tell("Not done: \(plainly(error))", maker)
                return nil
            }
            if let keep = out["keep"] {
                do { try await self.cache?.ask { try $0.keep(Outbox.kind, Outbox.key, keep.serialized) } } catch {
                    self.tell("Not kept on this device: \(plainly(error))", maker)
                    // (what the server answered is held all the same: begun again from what
                    // was kept before, the write is sent again under its id and answered again)
                    if maker != nil { return nil }
                }
            }
            self.hold(out)
            if let maker, let id = out["id"]?.string { self.makers[id] = Held(session: maker, showing: maker.name) }
            return out
        }
        guard let out else { return nil }
        follow(out, by: carrier)
        await show(out, maker)
        return out
    }

    /// The request a step says to make next, whatever the step came to, carried behind it; or
    /// the waiting until one may go.
    private func follow(_ out: JSON, by carrier: Carrier) {
        if let send = out["send"] {
            carry { await self.carry(send, by: carrier) }
        } else if let ask = out["ask"] {
            carry { await self.carry(ask: ask, by: carrier) }
        } else if out["again"]?.bool == true {
            let now = wait ?? retry.first
            wait = min(now * 2, retry.most)
            waiting?.cancel()
            waiting = Task { [weak self] in
                try? await Task.sleep(for: now)
                guard !Task.isCancelled else { return }
                self?.waiting = nil  // (it is this one: not cancelled by what it asks)
                await self?.send()
            }
        }
        if ["applied", "conflict", "named", "unnamed"].contains(out["did"]?.string) { wait = nil }
    }

    /// What a step came to, shown where it is to be seen: by the session whose write it was,
    /// and by any whose drawing is the copy's, which has the write laid over it.
    private func show(_ out: JSON, _ maker: Session?) async {
        let did = out["did"]?.string
        let id = out["id"]?.string
        let over = did == "applied" || out["draft"] != nil
        let made = id.flatMap { makers[$0] }
        let whose = maker ?? made?.session
        if over, let id { makers[id] = nil }
        if let tell = out["tell"]?.string { self.tell(tell, whose) }
        if out["refresh"]?.bool == true, let session = whose ?? live.last {
            carry { await session.bringAlong() }
        }
        guard over || did == "queued" || did == "discarded" else { return }
        for session in live where session !== whose && session.drawnFromCopy { await session.redraw() }
        guard let whose else { return }
        if did != "applied" {
            // (drawn from the copy, which has what waits laid over it; with none, the server's
            // drawing is what it was)
            if whose.hasGraph { await whose.redraw() }
        } else if whose.name == made?.showing {
            await whose.wroteShown()
        } else {
            // (gone elsewhere since: what is shown now is not drawn again for it)
            whose.onWrite?(whose)
        }
    }

    private func tell(_ text: String, _ session: Session?) {
        if let session { session.say(text) } else { for session in live { session.say(text) } }
    }

    // MARK: Requests

    private func carry(_ body: @escaping @MainActor () async -> Void) {
        carried += 1
        let mine = carried
        carrying[mine] = Task {
            await body()
            self.carrying[mine] = nil
        }
    }

    /// Wait until nothing is on its way (tests).
    func quiet() async { while let task = carrying.values.first { await task.value } }

    /// A write carried, and its answer handed back, whatever it is.
    private func carry(_ send: JSON, by carrier: Carrier) async {
        var headers = (send["headers"]?.object ?? [:]).compactMapValues(\.string)
        headers["Content-Type"] = "application/json"
        var step = await answer(
            ServerRequest(
                method: send["method"]?.string ?? "POST", path: send["path"]?.string ?? "", headers: headers,
                body: Data((send["body"] ?? .null).serialized.utf8)), carrier)
        step["op"] = "answer"
        step["id"] = send["id"] ?? .null
        step["under"] = send["under"] ?? .null
        await self.step(.object(step), by: carrier)
    }

    /// The read the core asks for in a write's place, for the pairing its answer names.
    private func carry(ask: JSON, by carrier: Carrier) async {
        // (never answered on the way from what was kept: it is asked for its headers)
        var step = await answer(
            ServerRequest(
                method: ask["method"]?.string ?? "GET", path: ask["path"]?.string ?? "", headers: ["Cache-Control": "no-store"]),
            carrier)
        step["op"] = "asked"
        step["under"] = ask["under"] ?? .null
        await self.step(.object(step), by: carrier)
    }

    /// What came of a request, as the core reads it: any answer by its status and headers;
    /// none, by why.
    private func answer(_ asked: ServerRequest, _ carrier: Carrier) async -> [String: JSON] {
        do {
            let answer = try await OutboxRequest.$isOne.withValue(true) { try await carrier.transport.answer(asked) }
            var said: [String: JSON] = ["status": .number(Double(answer.status)), "body": (try? JSON.parse(answer.body)) ?? .null]
            said["outcome"] = answer.headers["write-outcome"].map(JSON.string)
            said["pairing"] = answer.headers["write-pairing"].map(JSON.string)
            return said
        } catch let error as NotWritable {
            // (there is no server to wait for: the transport's own refusal)
            return ["status": 400, "body": ["error": .string(error.description)]]
        } catch {
            return ["error": .string(plainly(error))]
        }
    }

    /// What an answer to any other request says: the server is there, and which pairing is in
    /// force (`name`, its Write-Pairing), the request made under `under`.
    nonisolated func heard(_ name: String?, under: Double) {
        let (waits, new) = said.withLock { said -> (Bool, Bool) in
            let heard = name.map { Heard(name: $0, under: under) }
            let new = heard != nil && heard != said.heard
            if let heard { said.heard = heard }
            defer { said.waits = false }
            return (said.waits, new)
        }
        guard waits || new else { return }
        Task { @MainActor in
            if new, let name, let session = self.live.last {
                await self.step(["op": "paired", "name": .string(name), "under": .number(under)], by: session.carrier)
            }
            if waits { await self.sendAgain() }
        }
    }
}

/// Whether the request being made is an outbox's own: its answer is handed back with the step
/// it answers, and it goes though a read has just failed.
enum OutboxRequest {
    @TaskLocal static var isOne = false
}

/// A carrier that tells the outbox what every answer says of the pairing in force, and that
/// the server is there.
struct HearingExchange: HTTPExchange {
    let inner: any HTTPExchange
    let outbox: Outbox

    private func hearing<T: Sendable>(_ headers: (T) -> [String: String], _ body: () async throws -> T) async throws -> T {
        let under = outbox.said.withLock { $0.pairing }
        let out = try await body()
        if !OutboxRequest.isOne { outbox.heard(headers(out)["write-pairing"], under: under) }
        return out
    }

    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let answer = try await respond(request)
        return (answer.status, answer.body)
    }
    func respond(_ request: URLRequest) async throws -> HTTPAnswer {
        try await hearing(\.headers) { try await inner.respond(request) }
    }
    func lines(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>) {
        try await inner.lines(request)
    }
    func arriving(_ request: URLRequest) async throws -> HTTPArriving {
        try await hearing(\.headers) { try await inner.arriving(request) }
    }
    func warm() async { await inner.warm() }
    func close() async { await inner.close() }
}

extension HTTPTransport {
    /// What learns whether the server answers, where the carrier has it.
    var backoff: Reachability? {
        let carrier = (exchange as? HearingExchange)?.inner ?? exchange
        return (carrier as? BackoffExchange)?.reachability
    }
}

import Foundation
import os

// MARK: - Panes that follow their sources, on one stream
//
// A view whose source says `:follow` shows work going on in the background (an upload
// being ingested, a task run): it is watched, not read, so it is kept current while it is
// on screen, as the browser keeps its figure (co.fwoar.moldable.follow; facts#7ac442e1,
// ticket:2144b401). Every pane a session follows comes on one stream of the server's
// (facts#e0a96377, ticket:acf33e88): opened when something is first followed, kept, and
// told what it carries by small requests as panes come and go — never one stream a pane,
// which would hold the connection's streams and a host's few connections. What to ask
// (`Core.followRequests`), what an event is and whose (`Core.followEvent`), what a refusal
// means (`Core.followRefused`) and what each payload makes of a pane (`Core.followAnswered`)
// are the core's (loop/follow-requests, follow-event, follow-refused, follow-answered,
// over co.fwoar.moldable.progress); the session sends the requests through its transport —
// a stream of Server-Sent Events over HTTP and over Iroh alike (`Transport.stream`) — and
// hands each pane the core made to what follows it. A page is never followed: nothing it
// draws says "follow" (facts#e90bbcd2).

let followLog = Logger(subsystem: "co.fwoar.moldable", category: "follow")

/// The session's one stream, and what follows what comes on it.
@MainActor
final class FollowStream {
    /// A pane on screen that follows the source `key`, the pane last made of it, and where
    /// what is made next goes.
    struct Follower {
        let key: String
        var pane: JSON
        let yield: (JSON) -> Void
        let finish: () -> Void
    }
    var followers: [UUID: Follower] = [:]
    /// The sources followed: key -> what is asked for it (`followAsked`'s body).
    var sources: [String: JSON] = [:]
    /// The keys the server carries, the stream's id once it said it, and whether it is
    /// being opened.
    var held: [String] = []
    var stream: String?
    var opening = false
    var reading: Task<Void, Never>?
    /// How long before a stream that dropped is opened again (doubling, to the session's most).
    var wait: Duration?
    /// A reconciling under way, and whether another is due after it.
    var reconciling = false
    var again = false
    /// How many times a stream was opened: what a test counts.
    var opened = 0

    /// The stream let go of: what it carried is carried by none.
    func drop() {
        reading?.cancel()
        reading = nil
        stream = nil
        held = []
        opening = false
    }
}

extension Session {
    /// What to ask to keep `pane` current -> {"path" "body" "key"}, or nil where it follows
    /// nothing: the core's to say.
    public func followAsked(_ pane: JSON) async -> JSON? {
        // (the many panes that follow nothing are not taken to the core)
        guard pane["follow"] != nil else { return nil }
        return try? await room.ask { try $0.followAsked(pane) }
    }

    /// `pane` kept current for as long as this is iterated (while its view is on screen):
    /// each pane the core says to draw (`Core.followAnswered`) from the events of the
    /// session's stream that are of the source `asked` names (`followAsked`), what can be
    /// done with it worked out first (`ready`). The source is carried on the session's one
    /// stream while anything follows it, and let go of after. A source the server refuses
    /// (no such route, a token that may not read), or a transport with no server to stream
    /// from, ends this. Logged (category follow).
    public func following(_ pane: JSON, asked: JSON) -> AsyncStream<JSON> {
        let key = asked["key"]?.string ?? (asked["path"]?.string ?? "/api/follow")
        let body = asked["body"] ?? [:]
        let (events, c) = AsyncStream<JSON>.makeStream()
        let id = UUID()
        follows.followers[id] = FollowStream.Follower(
            key: key, pane: pane, yield: { c.yield($0) }, finish: { c.finish() })
        follows.sources[key] = body
        c.onTermination = { @Sendable [weak self] _ in
            Task { @MainActor in self?.unfollow(id) }
        }
        reconcileFollows()
        return events
    }

    /// The follower `id` gone: its source let go of where nothing else follows it.
    private func unfollow(_ id: UUID) {
        guard let gone = follows.followers.removeValue(forKey: id) else { return }
        if !follows.followers.values.contains(where: { $0.key == gone.key }) {
            follows.sources[gone.key] = nil
            followLog.info("\(gone.key, privacy: .public) · let go")
        }
        reconcileFollows()
    }

    /// The followers of `keys` let go of: the server will not keep them current.
    private func release(_ keys: Set<String>) {
        for (id, f) in follows.followers where keys.contains(f.key) {
            follows.followers[id] = nil
            f.finish()
        }
        for key in keys { follows.sources[key] = nil }
        follows.held.removeAll { keys.contains($0) }
    }

    /// Make the stream carry what is followed now: the core says what to ask, one
    /// reconciling at a time (another asked meanwhile runs after it).
    func reconcileFollows() {
        if follows.reconciling {
            follows.again = true
            return
        }
        follows.reconciling = true
        let f = follows
        let said: JSON = [
            "followed": .object(f.sources), "held": .array(f.held.map(JSON.string)),
            "stream": f.stream.map(JSON.string) ?? .null, "opening": .bool(f.opening),
        ]
        Task { [self] in
            defer {
                f.reconciling = false
                if f.again {
                    f.again = false
                    reconcileFollows()
                }
            }
            guard let out = try? await room.ask({ try $0.followRequests(said) }) else { return }
            f.held = (out["held"]?.array ?? []).compactMap(\.string)
            f.opening = out["opening"]?.bool ?? false
            for request in out["requests"]?.array ?? [] {
                let path = request["path"]?.string ?? "/api/follow"
                let body = request["body"] ?? [:]
                if request["opens"]?.bool == true {
                    open(path, body)
                } else {
                    Task { [self] in await ask(path, body) }
                }
            }
        }
    }

    /// A request against the stream (a subscription, a letting go), and what its answer
    /// makes of the stream: the core's to say.
    private func ask(_ path: String, _ body: JSON) async {
        let keys = Set(
            (body["sources"]?.array ?? []).compactMap { $0["key"]?.string } + (body["keys"]?.array ?? []).compactMap(\.string))
        let status: Int
        do {
            _ = try await transport.write(path, body)
            return
        } catch let refused as HTTPTransport.Refused {
            status = refused.status
        } catch is NotWritable {
            status = 404
        } catch {
            status = 0
        }
        // (an answer about a stream since let go of is nobody's)
        guard body["stream"]?.string == follows.stream else { return }
        let said = (try? await room.ask { try $0.followRefused(path: path, status: status) }) ?? "again"
        followLog.info("\(path, privacy: .public) · answered \(status): \(said, privacy: .public)")
        switch said {
        case "reopen":
            follows.drop()
            reconcileFollows()
        case "unfollow":
            if path.hasSuffix("subscribe") && !path.hasSuffix("unsubscribe") { release(keys) }
        default:
            follows.held.removeAll { keys.contains($0) }
            try? await Task.sleep(for: followRetry)
            reconcileFollows()
        }
    }

    /// Open the session's stream, and read it: each event handed to the core
    /// (`Core.followEvent`), and what it says done. One that ends after a while (the
    /// server ends one after an hour) is opened again at once; one that fails, or ends at
    /// once, after a wait that doubles from `followRetry` to `followRetryMost`; one the
    /// server refuses, or a transport with no server, lets go of what it would carry.
    private func open(_ path: String, _ body: JSON) {
        let f = follows
        f.reading?.cancel()
        f.opened += 1
        let keys = Set((body["sources"]?.array ?? []).compactMap { $0["key"]?.string })
        f.reading = Task { [weak self] in
            let began = ContinuousClock.now
            var heard = 0
            var failure: Error?
            do {
                guard let self else { return }
                let events = try await self.transport.stream(path, body)
                followLog.info("stream · opened with \(keys.count) sources")
                for try await event in events {
                    heard += 1
                    await self.heard(event)
                }
            } catch {
                failure = error
            }
            guard !Task.isCancelled, let self else { return }
            self.ended(path, keys, heard: heard, after: ContinuousClock.now - began, failure)
        }
    }

    /// The stream ended (or failed: `failure`), having carried `heard` events.
    private func ended(_ path: String, _ keys: Set<String>, heard: Int, after: Duration, _ failure: Error?) {
        let f = follows
        let had = f.stream != nil
        f.drop()
        if let failure {
            let status: Int? =
                switch failure {
                case let refused as HTTPTransport.Refused: refused.status
                case is NotWritable: 404
                case is CancellationError: nil
                default: 0
                }
            guard let status else { return }
            Task { [self] in
                let said = (try? await room.ask { try $0.followRefused(path: path, status: status) }) ?? "again"
                if said == "unfollow" && !had {
                    followLog.error("stream · refused (\(status)), let go: \(String(describing: failure), privacy: .public)")
                    release(keys)
                    reconcileFollows()
                } else {
                    await reopen(after: heard > 0 ? nil : f.wait ?? followRetry)
                }
            }
            return
        }
        followLog.info("stream · ended after \(heard) events")
        Task { [self] in await reopen(after: heard > 0 || after > .seconds(5) ? nil : f.wait ?? followRetry) }
    }

    /// Open the stream again, after `wait` (doubled for next time), or at once.
    private func reopen(after wait: Duration?) async {
        if let wait {
            follows.wait = min(wait * 2, followRetryMost)
            try? await Task.sleep(for: wait)
        } else {
            follows.wait = nil
        }
        reconcileFollows()
    }

    /// An event of the stream: the core says whose it is, and each pane following that
    /// source is given what the core makes of it.
    private func heard(_ event: JSON) async {
        let said = (try? await room.ask { try $0.followEvent(event) }) ?? ["do": "keep"]
        switch said["do"]?.string {
        case "opened":
            follows.stream = said["stream"]?.string
            follows.opening = false
            follows.wait = nil
            reconcileFollows()
        case "route":
            guard let key = said["key"]?.string else { return }
            for id in follows.followers.keys where follows.followers[id]?.key == key {
                guard let shown = follows.followers[id]?.pane else { continue }
                let answer = try? await room.ask { try $0.followAnswered(pane: shown, payload: event) }
                if answer?["do"]?.string == "draw", let made = answer?["pane"] {
                    await ready(made)
                    guard follows.followers[id] != nil else { continue }
                    follows.followers[id]?.pane = made
                    follows.followers[id]?.yield(made)
                    followLog.info("\(key, privacy: .public) · drawn again")
                } else if let why = answer?["why"]?.string, why != "alive" {
                    followLog.info("\(key, privacy: .public) · kept: \(why, privacy: .public)")
                }
            }
        default:
            break
        }
    }
}

import Foundation
import os

// MARK: - A pane that follows its source
//
// A view whose source says `:follow` shows work going on in the background (an upload
// being ingested, a task run): it is watched, not read, so it is kept current while it is
// on screen, as the browser keeps its figure (co.fwoar.moldable.follow; facts#7ac442e1,
// ticket:2144b401). What to ask for it and what each answer makes of the pane are the
// core's (`Core.followAsked`, `Core.followAnswered`: loop/follow-asked, follow-answered,
// over co.fwoar.moldable.progress); the session opens the stream through its transport —
// a stream of Server-Sent Events over HTTP and over Iroh alike (`Transport.stream`) —
// hands each event to the core and gives the port the pane the core made. A page is never
// followed: nothing it draws says "follow" (facts#e90bbcd2).

let followLog = Logger(subsystem: "co.fwoar.moldable", category: "follow")

extension Session {
    /// What to ask to keep `pane` current -> {"path" "body" "key"}, or nil where it follows
    /// nothing: the core's to say.
    public func followAsked(_ pane: JSON) async -> JSON? {
        // (the many panes that follow nothing are not taken to the core)
        guard pane["follow"] != nil else { return nil }
        return try? await room.ask { try $0.followAsked(pane) }
    }

    /// `pane` kept current for as long as this is iterated (while its view is on screen):
    /// each pane the core says to draw (`Core.followAnswered`), from the events of the
    /// stream `asked` names (`followAsked`), what can be done with it worked out first
    /// (`ready`). A stream that ends after a while (the server ends one after an hour) is
    /// asked for again at once; one that fails, or ends at once, after a wait that doubles
    /// from `followRetry` to `followRetryMost`; one the server refuses (no such route, a
    /// token that may not read), or a transport with no server to stream from, is let go.
    /// Logged (category follow).
    public func following(_ pane: JSON, asked: JSON) -> AsyncStream<JSON> {
        let path = asked["path"]?.string ?? "/api/follow"
        let body = asked["body"] ?? [:]
        let key = asked["key"]?.string ?? path
        let first = followRetry
        let most = followRetryMost
        return AsyncStream { c in
            let task = Task { [weak self] in
                var current = pane
                var wait = first
                while !Task.isCancelled, let self {
                    let opened = ContinuousClock.now
                    var heard = 0
                    do {
                        try await self.read((path, body, key), &current, &heard) { c.yield($0) }
                        if Task.isCancelled { break }
                        followLog.info("\(key, privacy: .public) · ended after \(heard) events")
                        // (one that ended after a while is asked for again at once)
                        if heard > 0 || ContinuousClock.now - opened > .seconds(5) {
                            wait = first
                            continue
                        }
                    } catch {
                        if heard > 0 { wait = first }
                        if Task.isCancelled || !Self.followsAgain(after: error, key, wait) { break }
                    }
                    try? await Task.sleep(for: wait)
                    wait = min(wait * 2, most)
                }
                followLog.info("\(key, privacy: .public) · let go")
                c.finish()
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    /// One stream of a followed pane read to its end, counting in `heard` the events: each handed
    /// to the core with the pane drawn now (`current`), and what it says to draw given to
    /// `draw`, readied first.
    private func read(
        _ stream: (path: String, body: JSON, key: String), _ current: inout JSON, _ heard: inout Int, draw: (JSON) -> Void
    ) async throws {
        let key = stream.key
        let events = try await transport.stream(stream.path, stream.body)
        followLog.info("\(key, privacy: .public) · following")
        for try await event in events {
            heard += 1
            let shown = current
            let said = try await room.ask { try $0.followAnswered(pane: shown, payload: event) }
            if said["do"]?.string == "draw", let made = said["pane"] {
                current = made
                await ready(made)
                draw(made)
                followLog.info("\(key, privacy: .public) · drawn again")
            } else if let why = said["why"]?.string, why != "alive" {
                followLog.info("\(key, privacy: .public) · kept: \(why, privacy: .public)")
            }
        }
    }

    /// Whether a followed pane's stream is asked for again after `error`: not where it was
    /// let go (cancelled), the server refused it, or there is no server to stream from.
    private static func followsAgain(after error: Error, _ key: String, _ wait: Duration) -> Bool {
        switch error {
        case is CancellationError:
            return false
        case let refused as HTTPTransport.Refused where [400, 401, 403, 404].contains(refused.status):
            followLog.error("\(key, privacy: .public) · refused, let go: \(refused.description, privacy: .public)")
            return false
        case is NotWritable:
            followLog.info("\(key, privacy: .public) · no server to follow from")
            return false
        default:
            let why = String(describing: error)
            followLog.error("\(key, privacy: .public) · failed, again in \(wait.components.seconds)s: \(why, privacy: .public)")
            return true
        }
    }
}

import Foundation

// MARK: - The copy's graph brought to the server's by difference (co.fwoar.moldable.sync)
//
// The copy says what it is of by its mark (its version); the server answers that it is the
// same, the difference from it, the root of its tree to walk down, or the whole. What to ask,
// what an answer comes to and when it is over are the core's (`Core.syncStep`): this carries
// the requests and keeps what the core says. A difference is taken by a core loaded with the
// copy beside the one in use, which takes its place, as a newer copy does (`renew`); nothing
// shown is drawn again by it. It begins with what the outbox last said, and hands it at the end
// which of the device's own writes the copy has now.

extension Session {
    /// What catching up came to.
    enum CaughtUp: Sendable, Equatable {
        /// The copy was the server's.
        case same
        /// The copy kept is now the server's.
        case changed
        /// A write waits to be sent: the copy is not brought along until it has been answered.
        case held
        /// The server speaks none of it (one older than it, or a transport with no server):
        /// the copy is taken whole as before (`Transport.snapshot(holding:)`).
        case absent
    }

    /// Bring the copy's graph to the server's, one catching up at a time.
    func caughtUp(_ cache: OfflineCache) async throws -> CaughtUp {
        if let catchingUp { return try await catchingUp.value }
        let task = Task { try await self.catchUp(cache) }
        catchingUp = task
        defer { catchingUp = nil }
        return try await task.value
    }

    private func catchUp(_ cache: OfflineCache) async throws -> CaughtUp {
        await outbox.load(carrier)
        let version = await cache.ask { $0.hasSnapshot ? $0.snapshotVersion : nil }
        let (holds, settled) = outbox.said.withLock { ($0.holds, $0.settled) }
        var out = try await room.ask {
            try $0.syncStep(
                nil, ["op": "begin", "version": version.map(JSON.string) ?? .null, "holds": .bool(holds), "settled": settled])
        }
        // the last answer, and the core that has the copy once one is to be taken over it
        var body = Data()
        var taking: CoreRoom?
        while true {
            let state = out["state"]
            if let ask = out["ask"] {
                let walks = out["walk"]?.bool == true
                let answer: HTTPAnswer
                do { answer = try await transport.answer(Self.request(ask)) } catch is NotWritable { return .absent } catch {
                    let why = plainly(error)
                    _ = try? await (taking ?? room).ask { try $0.syncStep(state, ["op": "failed", "error": .string(why)]) }
                    throw error
                }
                body = answer.body
                out = try await (walks ? taking ?? room : room).ask { try $0.syncStep(state, Session.said(answer, whole: walks)) }
            } else if out["take"]?.bool == true {
                while let takingUp { await takingUp.value }
                // (the copy and the version it is at, read together)
                let kept = await cache.ask { c in c.snapshot.map { ($0, c.snapshotVersion) } }
                let core = room.another(name: Session.graphThread)
                taking = core
                out = try await core.ask { [body] in
                    if let (copy, _) = kept { try $0.load(snapshot: copy) }
                    return try $0.syncStep(
                        state,
                        [
                            "op": "take", "body": .string(String(decoding: body, as: UTF8.self)),
                            "version": kept?.1.map(JSON.string) ?? .null,
                        ])
                }
            } else {
                return try await caughtUp(out, cache, body, taking)
            }
        }
    }

    /// What a catching up came to: the copy kept, and then the outbox told what it has now.
    private func caughtUp(_ out: JSON, _ cache: OfflineCache, _ body: Data, _ taking: CoreRoom?) async throws -> CaughtUp {
        let version = out["version"]?.string
        let came: CaughtUp
        switch out["do"]?.string {
        case "held": return .held
        case "none": return .absent
        case "same":
            cache.later { $0.snapshotIsCurrent() }
            came = .same
        case "whole":
            try await cache.ask { try $0.saveSnapshot(String(decoding: body, as: UTF8.self), version: version) }
            came = .changed
        case "adopt":
            guard let taking, let version else { throw Core.Failure(description: "the core has no copy to keep") }
            let text = try await taking.ask { try $0.syncSnapshot() }
            try await cache.ask { try $0.saveSnapshot(text, version: version) }
            await adopt(taking, version: version)
            came = .changed
        default:
            throw HTTPTransport.Refused(
                status: Int(out["status"]?.number ?? 0),
                message: out["message"]?.string ?? out["error"]?.string ?? "the copy could not be brought to the server's")
        }
        if let refreshed = out["refreshed"], !refreshed.isNull { await outbox.step(refreshed, by: carrier) }
        // (the server's graph was still being built: what was written is not in it yet)
        if out["again"]?.bool == true { outbox.bringAgain() } else { outbox.brought() }
        return came
    }

    /// The request the core says to make: a GET with its query, a POST with its body.
    private nonisolated static func request(_ ask: JSON) -> ServerRequest {
        var parts = URLComponents()
        let query = ask["query"]?.object ?? [:]
        parts.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]?.string ?? "") }
        var asked = ServerRequest(
            method: ask["method"]?.string ?? "GET", path: ask["path"]?.string ?? "",
            query: query.isEmpty ? nil : parts.percentEncodedQuery, headers: ["Cache-Control": "no-store"])
        if let body = ask["body"] {
            asked.headers["Content-Type"] = "application/json"
            asked.body = Data(body.serialized.utf8)
        }
        return asked
    }

    /// An answer as the core is told it (`whole`: with its body; of a refusal, its error).
    private nonisolated static func said(_ answer: HTTPAnswer, whole: Bool) -> JSON {
        var said: [String: JSON] = ["op": "answer", "status": .number(Double(answer.status))]
        said["kind"] = answer.headers["graph-sync"].map(JSON.string)
        said["mark"] = answer.headers["graph-mark"].map(JSON.string)
        if answer.headers["graph-behind"] != nil { said["behind"] = true }
        if whole { said["body"] = .string(String(decoding: answer.body, as: UTF8.self)) }
        if answer.status >= 400 {
            said["error"] = (try? JSON.parse(answer.body))?["error"] ?? .string(String(decoding: answer.body.prefix(200), as: UTF8.self))
        }
        return .object(said)
    }

    /// The core that took the difference holds the copy kept: where one is in use, it takes
    /// its place, given the components; where none is, the copy waits to be needed.
    private func adopt(_ core: CoreRoom, version: String) async {
        hasGraph = true
        while let takingUp { await takingUp.value }
        guard let library = loaded?.library else { return }
        // (failing, the one in use stands, and `renew` loads the copy kept the long way)
        guard (try? await core.ask({ try $0.setLibrary(library) })) != nil else { return }
        graph = core
        loaded = Loaded(version: version, library: library)
    }
}

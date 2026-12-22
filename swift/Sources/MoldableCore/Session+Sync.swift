import Foundation

// MARK: - The copy's graph brought to the server's by difference (co.fwoar.moldable.sync)
//
// The copy says what it is of by its mark (its version); the server answers that it is the
// same, the difference from it, the root of its tree to walk down, or the whole. What to ask
// and what an answer comes to are the core's (`Core.syncAsk`, `syncTake`): this carries the
// requests and keeps what the core says. A difference is taken by a core loaded with the copy
// beside the one in use, which takes its place, as a newer copy does (`renew`); nothing shown
// is drawn again by it.

extension Session {
    /// What catching up came to.
    enum CaughtUp: Sendable, Equatable {
        /// The copy was the server's.
        case same
        /// The copy kept is now the server's.
        case changed
    }

    /// Bring the copy's graph to the server's, one catching up at a time -> nil where the
    /// server speaks none of it (one older than it, or a transport with no server): the
    /// copy is then taken whole as before (`Transport.snapshot(holding:)`).
    func caughtUp(_ cache: OfflineCache) async throws -> CaughtUp? {
        if let catchingUp { return try await catchingUp.value }
        let task = Task { try await self.catchUp(cache) }
        catchingUp = task
        defer { catchingUp = nil }
        return try await task.value
    }

    private func catchUp(_ cache: OfflineCache) async throws -> CaughtUp? {
        let version = await cache.ask { $0.hasSnapshot ? $0.snapshotVersion : nil }
        let asked = try await room.ask { try $0.syncAsk(version: version) }
        guard let first = try await syncGet(asked["path"]?.string ?? "/api/sync", asked["query"]?.object ?? [:]) else {
            return nil
        }
        switch first.headers["graph-sync"] {
        case "whole":
            try await keepWhole(first, in: cache)
            return .changed
        case "same":
            cache.later { $0.snapshotIsCurrent() }
            return .same
        case "difference", "walk":
            return try await taken(first, in: cache)
        default:
            return nil
        }
    }

    /// GET a route of the sync -> its answer; nil where the server has no such route or the
    /// transport no server.
    private func syncGet(_ path: String, _ query: [String: JSON]) async throws -> HTTPAnswer? {
        var parts = URLComponents()
        parts.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]?.string ?? "") }
        let asked = ServerRequest(path: path, query: parts.percentEncodedQuery, headers: ["Cache-Control": "no-store"])
        let answer: HTTPAnswer
        do { answer = try await transport.answer(asked) } catch is NotWritable { return nil }
        if answer.status == 404 { return nil }
        try refused(answer)
        return answer
    }

    private func refused(_ answer: HTTPAnswer) throws {
        guard answer.status != 200 else { return }
        let json = (try? JSON.parse(answer.body)) ?? .null
        throw HTTPTransport.Refused(
            status: answer.status,
            message: json["error"]?.string ?? String(decoding: answer.body.prefix(200), as: UTF8.self))
    }

    /// The snapshot sent whole, kept with the mark it came with.
    private func keepWhole(_ answer: HTTPAnswer, in cache: OfflineCache) async throws {
        let text = String(decoding: answer.body, as: UTF8.self)
        let mark = answer.headers["graph-mark"]
        try await cache.ask { try $0.saveSnapshot(text, version: mark) }
    }

    /// The whole, asked for where the copy cannot follow a difference.
    private func whole(in cache: OfflineCache) async throws -> CaughtUp {
        guard let answer = try await syncGet("/api/sync", ["whole": "1"]), answer.headers["graph-sync"] == "whole" else {
            throw HTTPTransport.Refused(status: 0, message: "the server did not send the whole graph")
        }
        try await keepWhole(answer, in: cache)
        return .changed
    }

    /// A difference or a walk, taken by a core loaded with the copy: its requests carried
    /// until it says it is done, the copy it then holds kept.
    private func taken(_ first: HTTPAnswer, in cache: OfflineCache) async throws -> CaughtUp {
        while let takingUp { await takingUp.value }
        // (the copy and the version it is at, read together)
        let kept = await cache.ask { c in c.snapshot.map { ($0, c.snapshotVersion) } }
        guard let (copy, version) = kept else { return try await whole(in: cache) }
        let core = room.another(name: Session.graphThread)
        try await core.ask { try $0.load(snapshot: copy) }
        var said = try await core.ask { try $0.syncTake(first.body, version: version) }
        var rounds = 0
        while let ask = said["ask"], rounds < 32 {
            rounds += 1
            let asked = ServerRequest(
                method: ask["method"]?.string ?? "POST", path: ask["path"]?.string ?? "/api/sync-nodes",
                headers: ["Content-Type": "application/json", "Cache-Control": "no-store"],
                body: Data((ask["body"] ?? .null).serialized.utf8))
            let answer = try await transport.answer(asked)
            // (409: the server let the tree go meanwhile)
            guard answer.status == 200 else { return try await whole(in: cache) }
            said = try await core.ask { try $0.syncTake(answer.body, version: version) }
        }
        if let version = said["done"]?["version"]?.string {
            let text = try await core.ask { try $0.syncSnapshot() }
            try await cache.ask { try $0.saveSnapshot(text, version: version) }
            await adopt(core, version: version)
            return .changed
        }
        if said["same"] != nil {
            cache.later { $0.snapshotIsCurrent() }
            return .same
        }
        return try await whole(in: cache)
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

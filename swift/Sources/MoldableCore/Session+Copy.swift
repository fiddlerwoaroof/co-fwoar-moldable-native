import Foundation

// MARK: - The copy kept, and the core that draws from it

extension Session {
    static let graphThread = "co.fwoar.moldable.graph"

    /// The copy a core holds, but for its text.
    struct Loaded {
        let version: String?
        var library: [String: String]
    }

    /// Have the copy kept loaded into the core that draws, if it has not been: by whatever
    /// first needs it (`readied`), or where the server was found out of reach. Never merely
    /// because there is one: online the server draws, and a graph in memory is large.
    func takeUp() {
        guard hasGraph, loaded == nil, takingUp == nil, let cache else { return }
        load(from: cache)
    }

    /// The core with the graph of the copy kept, loaded now if it was not yet -> nil where
    /// there is none. One in use is not waited for while a newer one is made ready (`renew`).
    /// What makes one drawing of several questions asks them all of the core this gave: the
    /// next may hold another graph.
    func readied() async -> CoreRoom? {
        await outbox.load(carrier)
        if loaded == nil {
            takeUp()
            await takingUp?.value
        }
        return loaded == nil ? nil : graph
    }

    /// The copy kept has changed: where one is in use the new one is loaded into a core beside
    /// it, which takes its place once it is ready; where none is, it waits to be needed.
    func renew() async {
        hasGraph = true
        guard let cache else { return }
        while let takingUp { await takingUp.value }
        guard loaded != nil else { return }
        load(from: cache)
        await takingUp?.value
    }

    private func load(from cache: OfflineCache) {
        // (a core with no graph has drawn nothing of one: the first is loaded into it, and the
        // views it keeps stay)
        let before = loaded
        let into = before == nil ? graph : room.another(name: Session.graphThread)
        takingUp = Task { [weak self] in
            let kept = await cache.ask { $0.copy(unless: before) }
            var failure: Core.Failure?
            if case .changed(let copy) = kept {
                do { try await into.ask { try $0.load(copy).get() } } catch {
                    failure = error as? Core.Failure ?? Core.Failure(description: plainly(error))
                }
            }
            self?.took(kept, in: into, failure)
        }
    }

    private func took(_ kept: OfflineCache.Kept, in core: CoreRoom, _ failure: Core.Failure?) {
        takingUp = nil
        switch kept {
        case .same: break
        case .none: hasGraph = loaded != nil
        case .changed(let copy):
            if let failure {
                // (the one in use, if there is one, still is)
                hasGraph = loaded != nil
                notice = "The offline copy couldn't be read. \(failure.description)"
            } else {
                graph = core
                loaded = Loaded(version: copy.version, library: copy.library)
            }
        }
    }

    /// The components as they now are, given to the core that draws from the copy, and kept.
    func take(library: [String: String]) async {
        cache?.later { try? $0.saveLibrary(library) }
        while let takingUp { await takingUp.value }
        guard loaded != nil else { return }  // (it will be given those kept)
        do {
            try await graph.ask { try $0.setLibrary(library) }
            loaded?.library = library
        } catch { notice = "The offline copy couldn't be read. \(plainly(error))" }
    }

    /// Copy what it takes to read without the server: the graph (by difference from the
    /// copy kept, where the server speaks it: `caughtUp`), the components,
    /// the listing, and every UI's source. -> how many UIs were kept. `quietly`: asked
    /// for behind what is shown (a drawing from the copy was not the server's), so
    /// nothing is said of it, done or failed.
    @discardableResult
    public func sync(quietly: Bool = false) async -> Int {
        guard let cache else { return 0 }
        do {
            // brought to the server's by difference (`caughtUp`); where the server speaks
            // none, asked for whole by the version kept: unchanged, it is not sent again. (While
            // a write waits the copy's graph is left as it is: `held`.)
            if try await caughtUp(cache) == .absent {
                let settled = outbox.said.withLock { $0.settled }
                let snapshot = try await transport.snapshot(holding: await cache.ask { $0.hasSnapshot ? $0.snapshotVersion : nil })
                try await cache.ask {
                    if let text = snapshot.text {
                        try $0.saveSnapshot(text, version: snapshot.version)
                    } else {
                        $0.snapshotIsCurrent()
                    }
                }
                // (the graph as it is, the device's own applied writes in it)
                if settled != [] { await outbox.step(["op": "refreshed", "ids": settled], by: carrier) }
            }
            let library = try await transport.library()
            let listing = try await transport.listing()
            try await cache.ask {
                try $0.saveLibrary(library)
                try $0.saveListing(listing)
            }
            uis = listing
            markOnline()
            let kept = try await keepSources(of: listing, in: cache)
            if quietly {
                await renew()
                return kept
            }
            notice = nil
            await renew()
            // (what went wrong taking it up is not said over)
            guard notice == nil else { return kept }
            let said = "Copied \(kept) UIs to read offline."
            notice = said
            // said, then gone: a success is not left standing under the page
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                if self?.notice == said { self?.notice = nil }
            }
            return kept
        } catch {
            if quietly { return 0 }
            notice = "Couldn't copy for offline reading. \(plainly(error))"
            retry = { [weak self] in await self?.sync() }
            return 0
        }
    }

    private func keepSources(of listing: [UIEntry], in cache: OfflineCache) async throws -> Int {
        if let sources = try? await transport.sources() {
            // every source in one answer
            let found = listing.compactMap { ui in sources[ui.name].map { (ui.name, $0) } }
            try await cache.ask { cache in for (name, source) in found { try cache.saveSource(name, source) } }
            return found.count
        }
        var kept = 0
        for ui in listing {
            if let source = try? await transport.panes(name: ui.name, state: [:]).source {
                try await cache.ask { try $0.saveSource(ui.name, source) }
                kept += 1
            }
        }
        return kept
    }
}

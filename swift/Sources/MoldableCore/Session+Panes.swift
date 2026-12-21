import Foundation

// MARK: - A tree not shown

extension Session {
    public func refreshListing() async {
        do {
            uis = try await transport.listing()
            markOnline()
            cache?.later { [uis] in try? $0.saveListing(uis) }
        } catch {
            if let kept = await cache?.ask({ $0.listing }) ?? nil {
                uis = kept
                markOffline()
                notice = offlineNotice(error)
            } else {
                notice = "Couldn't list the UIs. \(plainly(error))"
                retry = { [weak self] in await self?.refreshListing() }
            }
        }
    }

    /// What a tree the server drew came with is kept to draw it again without the server —
    /// its source, and whatever the application keeps (`received`) — while it is being shown.
    func keep(_ name: String, _ tree: PaneTree) {
        guard let cache else { return received?(name, tree) ?? () }
        cache.later { [received] cache in
            if let source = tree.source { try? cache.saveSource(name, source) }
            received?(name, tree)
        }
    }

    /// A UI's source as the copy keeps it.
    func kept(source name: String) async -> String? { await cache?.ask { $0.source(name) } ?? nil }

    /// What is said while the tree shown was drawn from the copy, and why: what went
    /// wrong asking the server (it is not the same to fix a server that is down, a device
    /// not paired, a network that refuses).
    func offlineNotice(_ error: Error) -> String {
        let when = cache?.syncedAt.map { " of \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        return "Offline: reading the copy\(when). \(plainly(error))"
    }

    /// A UI's pane tree in a state, not shown (a card, a sheet's view). Local first, as a
    /// tree shown is: the core's from the copy where the copy holds all it needs (the
    /// server asked behind it, what its answer came with kept for the next time); else
    /// the server's, waited for `patience` at most where the copy can draw it at all —
    /// and the copy's, the server out of reach or slow.
    public func panes(_ name: String, state: JSON) async throws -> PaneTree {
        if drawsFirst, hasGraph, let drawn = try? await fromCopy(name, state, whole: true) {
            await ready(drawn.tree.root)
            let transport = transport
            Task { [weak self] in
                if let tree = try? await transport.panes(name: name, state: state) { self?.keep(name, tree) }
            }
            return drawn.tree
        }
        let transport = transport
        let asked = Task { () -> Answered in
            do { return .success(try await transport.panes(name: name, state: state)) } catch { return .failure(error) }
        }
        let answered = drawsFirst && hasGraph ? await Self.within(patience, asked) : await asked.value
        if case .success(let tree) = answered {
            keep(name, tree)
            await ready(tree.root)
            return tree
        }
        guard let graph = await readied(), let source = await kept(source: name) else {
            if case .failure(let error) = answered { throw error }
            return try await asked.value.get()
        }
        let frame = frame
        var tree = try await graph.ask { try $0.panes(source: source, state: state, frame: frame) }
        tree.source = source
        await ready(tree.root)
        return tree
    }
}

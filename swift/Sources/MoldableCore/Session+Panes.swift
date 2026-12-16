import Foundation

// MARK: - A tree not shown

extension Session {
    public func refreshListing() async {
        do {
            uis = try await transport.listing()
            markOnline()
            try? cache?.saveListing(uis)
        } catch {
            if let kept = cache?.listing {
                uis = kept
                markOffline()
                notice = offlineNotice(error)
            } else {
                notice = "Couldn't list the UIs. \(plainly(error))"
                retry = { [weak self] in await self?.refreshListing() }
            }
        }
    }

    /// What is said while the tree shown was drawn from the copy, and why: what went
    /// wrong asking the server (it is not the same to fix a server that is down, a device
    /// not paired, a network that refuses).
    func offlineNotice(_ error: Error) -> String {
        let when = cache?.syncedAt.map { " of \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        return "Offline: reading the copy\(when). \(plainly(error))"
    }

    /// A UI's pane tree in a state, not shown (a card, a sheet's view): the server's,
    /// else — the server out of reach — the core's from the copy, where it has one.
    public func panes(_ name: String, state: JSON) async throws -> PaneTree {
        do {
            let tree = try await transport.panes(name: name, state: state)
            if let source = tree.source { try? cache?.saveSource(name, source) }
            received?(name, tree)
            await ready(tree.root)
            return tree
        } catch {
            guard await readied(), let source = cache?.source(name) else { throw error }
            var tree = try await room.ask { try $0.panes(source: source, state: state) }
            tree.source = source
            await ready(tree.root)
            return tree
        }
    }
}

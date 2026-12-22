import Foundation

// MARK: - What the session wrote itself (facts#fb0046ce)

// A change from another session, an agent or a file edited on disk is only noted
// (`changed`, facts#8d71877c); what the reader wrote through a command of this session's
// own is drawn again whole, as it now is — the drawing the write's rebuild brings
// included. Each write is held by what was shown (`written`) until the rebuild that
// follows it has ended; which writes are held, and whether what came is the session's own
// doing, is the core's to say (`Core.wrote`, `Core.rebuilt`). A change from elsewhere
// that comes in the same rebuild is drawn with it: that rebuild is the one the write
// asked for.

extension Session {
    /// What is shown, as the session's writes are held by: its document's name and state.
    var shownKey: JSON? {
        guard case .document(let now) = displayed else { return nil }
        return .array([.string(now.name), now.state])
    }

    /// A command of the session's own has written (the `change` command, the schema, a
    /// page saved …): held by what is shown, the application told (`onWrite`: it follows
    /// the rebuild the write began), and what is shown drawn again — the server's drawing,
    /// not the copy's first, which is older than the write and would only be noted.
    public func wroteShown() async {
        guard let key = shownKey else { return }
        let held = written
        if let now = try? await room.ask({ try $0.wrote(written: held, key: key) }) { written = now }
        onWrite?(self)
        guard case .document(let now) = displayed else { return }
        await fetchDocument(name: now.name, state: now.state, scroll: now.scroll, fromServer: true) { [weak self] in
            await self?.redraw()
        }
    }

    /// A rebuild of the graph the application followed has ended (`rebuilt`: whether one
    /// was under way): the writes held are let go of as the core says, and — where one was
    /// — what is shown is asked for again, the core told whether it is the session's own
    /// doing (`askUnderneath`).
    public func rebuildEnded(rebuilt: Bool) async {
        let held = written
        var own = false
        if let key = shownKey, let said = try? await room.ask({ try $0.rebuilt(written: held, key: key) }) {
            own = said["own"]?.bool == true
            written = said["written"] ?? []
        } else {
            written = []
        }
        if rebuilt { await askUnderneath(own: own) }
    }
}

import Foundation

// MARK: - The copy brought up to date by difference (co.fwoar.moldable.sync)

extension Core {
    /// What a copy whose version is `version` (its mark, an ETag, or nil) asks the server
    /// first: {"path" "query"}. Needs no graph.
    public func syncAsk(version: String?) throws -> JSON {
        try json("syncAsk", [version.map { $0 as Any } ?? NSNull()])
    }

    /// The copy brought to the server's a step at a time: `state` what the last step answered
    /// as "state" (nil to begin), `said` what happened -> what is to be done next: "ask" a
    /// request to carry, "take" the answer's body to a core with the copy loaded, or "do", what
    /// it came to (co.fwoar.moldable-native.loop/catch-up). A "take" and a walk's answers are
    /// asked of the core that has the copy.
    public func syncStep(_ state: JSON?, _ said: JSON) throws -> JSON {
        try json("syncStep", [state?.serialized ?? "", said.serialized])
    }

    /// An effect `run` left for the host -> {"step"}, the outbox's step it is (the port adds
    /// the id it makes), {"lacks" why} for a write that cannot be made; `.null` for an effect
    /// that writes nothing this way.
    public func outboxEffect(_ effect: JSON) throws -> JSON { try json("outboxEffect", [effect.serialized]) }

    /// A step of the outbox held (its text as last answered; nil for none yet) -> the outbox to
    /// hold and what the port does next (co.fwoar.moldable-native.loop/outbox-step).
    public func outboxStep(_ held: String?, _ step: JSON) throws -> JSON {
        try json("outboxStep", [held ?? "", step.serialized])
    }

    /// An answer of the server's (its body: GET /api/sync's or POST /api/sync-nodes's)
    /// taken over the graph loaded, kept at `version` (a difference from another copy is
    /// not laid over it) -> {"done": {"version"}} (the graph loaded is now the
    /// server's), {"same": {"version"}}, {"ask": {"method" "path" "body"}} (a walk's next
    /// request) or {"whole": why} (the copy cannot follow it: ask for the whole).
    public func syncTake(_ answer: Data, version: String?) throws -> JSON {
        try json("syncTake", [String(decoding: answer, as: UTF8.self), version.map { $0 as Any } ?? NSNull()])
    }

    /// The graph loaded, as the server writes a snapshot: what the copy keeps.
    public func syncSnapshot() throws -> String {
        guard let text = try string("syncSnapshot", []) else { throw Failure(description: "syncSnapshot: no graph is loaded") }
        return text
    }

    /// The root of the tree of the facts of the graph loaded: what it holds, in one hash.
    public func syncRoot() throws -> String? { try string("syncRoot", []) }
}

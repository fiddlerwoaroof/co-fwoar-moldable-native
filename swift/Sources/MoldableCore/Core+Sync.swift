import Foundation

// MARK: - The copy brought up to date by difference (co.fwoar.moldable.sync)

extension Core {
    /// What a copy whose version is `version` (its mark, an ETag, or nil) asks the server
    /// first: {"path" "query"}. Needs no graph.
    public func syncAsk(version: String?) throws -> JSON {
        try json("syncAsk", [version.map { $0 as Any } ?? NSNull()])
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

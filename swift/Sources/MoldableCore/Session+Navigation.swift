import Foundation

// MARK: - Addresses: following them, back and forward

extension Session {
    var historyState: JSON {
        [
            "address": address.map(JSON.string) ?? .null,
            "back": .array(backList.map(JSON.string)),
            "forward": .array(forwardList.map(JSON.string)),
        ]
    }

    @discardableResult
    func applyHistory(from base: JSON, op: JSON) async -> JSON? {
        guard let next = try? await room.ask({ try $0.historyStep(state: base, op: op) }) else { return nil }
        address = next["address"]?.string
        backList = (next["back"]?.array ?? []).compactMap(\.string)
        forwardList = (next["forward"]?.array ?? []).compactMap(\.string)
        return next
    }

    /// Follow a link in what is drawn: an address inside the application goes through
    /// its route table to the command it runs, through the one loop (as the browser's
    /// router does), and becomes the address shown, the one before it kept to go back
    /// to; a link to a place in what is shown (`#id`) is pointed at, nothing run.
    /// -> false for an address outside the application (the host opens it).
    @discardableResult
    public func follow(_ href: String) async -> Bool {
        let before = historyState
        switch await go(to: href, following: true) {
        case .outside: return false
        case .shown(let shown):
            await inTurn { _ = await applyHistory(from: before, op: ["op": "visit", "to": .string(shown)]) }
            await settled()
        case .nowhere: break
        }
        return true
    }

    /// Where what an effect showed is, said by the effect, while a routed command or a
    /// followed address is being shown: the address becomes this one, with no step of its
    /// own in the history (as the browser's `history.replaceState`: a note's address,
    /// `/ann:<id>`, is its page's at the note). Outside one it changes nothing: only what
    /// the route table routes is routing.
    public func shown(at shownAt: String?) {
        guard visit?.id == navigation, let shownAt else { return }
        visit?.replaced = shownAt
    }

    /// The query of the address being followed ({name: value}, decoded): the state a UI's
    /// address carries (`/ui/inspect?path=…`), as the browser reads it. Empty outside a
    /// navigation, and to one overtaken.
    public var query: [String: String] { visit?.id == navigation ? visit?.query ?? [:] : [:] }

    /// The state the address being followed carries in its query, for a UI shown by it.
    public var queryState: JSON { .object(query.mapValues { .string($0) }) }

    /// An address's query as {name: value}, decoded by `co.fwoar.moldable-native.loop/parse-address`.
    public func queryItems(of address: String) async -> [String: String] {
        guard let query = (try? await room.ask { try $0.parseAddress(address) })?["query"]?.object else { return [:] }
        return query.compactMapValues(\.string)
    }

    /// Back to the address shown before this one -> whether there was one.
    @discardableResult
    public func goBack() async -> Bool { await step("back") }

    /// Forward to the address gone back from -> whether there was one.
    @discardableResult
    public func goForward() async -> Bool { await step("forward") }

    private func step(_ op: String) async -> Bool {
        let to: String? = await inTurn {
            let from = historyState
            guard let step = try? await room.ask({ try $0.historyStep(state: from, op: ["op": .string(op)]) }),
                let to = step["target"]?.string
            else { return nil }
            backList = (step["back"]?.array ?? []).compactMap(\.string)
            forwardList = (step["forward"]?.array ?? []).compactMap(\.string)
            return to
        }
        guard let to else { return false }
        if case .shown(let shown) = await go(to: to) { address = shown }
        await settled()
        return true
    }

    /// What came of an address gone to: what it shows is shown, at this address; it is
    /// outside the application; or nothing was run, or a later navigation overtook it.
    private enum Gone {
        case shown(String)
        case outside
        case nowhere
    }

    /// Where an address leads, as the core reads it.
    private enum Leads: Sendable {
        case outside
        case nowhere
        case anchor(String)
        case to(address: String, parsed: JSON)
    }

    private func leads(_ href: String, following: Bool) async -> Leads {
        let read = try? await room.ask { core -> Leads in
            guard let parsed = try core.parseAddress(href) else { return .outside }
            if parsed["external"]?.bool == true { return .outside }
            if !following { return .to(address: href, parsed: parsed) }
            if let anchor = parsed["anchor"]?.string { return .anchor(anchor) }
            guard let shown = parsed["shown"]?.string else { return .outside }
            return try core.parseAddress(shown).map { .to(address: shown, parsed: $0) } ?? .nowhere
        }
        return read ?? .outside
    }

    /// Show what an address shows (a path, and a fragment to point at), by the route
    /// table, through the one loop. `following`: a link as it is written, which may be a
    /// place in what is shown, or lead outside.
    private func go(to href: String, following: Bool = false) async -> Gone {
        var (gone, mine): (Gone, Int?) = (.nowhere, nil)
        var parsed: JSON = [:]
        if frame == nil, let frameName {
            // (a link out, or to a place in what is shown, needs no frame)
            if following, case .outside = await leads(href, following: true) { return .outside }
            await loadFrame(frameName)
        }
        func issue(_ table: JSON?) async throws -> Issued? {
            switch await leads(href, following: following) {
            case .outside: gone = following ? .outside : .nowhere
            case .nowhere: break
            case .anchor(let anchor): point(at: anchor)
            case .to(let address, let read):
                guard read["external"]?.bool != true, let path = read["path"]?.string else { break }
                guard let frame, let table else {
                    notice = "no route table to follow \(address) by"
                    break
                }
                guard let command = try await room.ask({ try $0.address(table: table, frame: frame, path: path) }) else {
                    notice = "nothing is at \(path)"
                    break
                }
                navigation += 1
                visit = Visit(id: navigation, query: (read["query"]?.object ?? [:]).compactMapValues(\.string))
                (mine, gone, parsed) = (navigation, .shown(address), read)
                return Issued(command: command, fromAddress: true)
            }
            return nil
        }
        if await tableInForce() == nil {
            // before any UI is shown, and without a frame: where it leads is all there is to say
            _ = try? await issue(nil)
            return gone
        }
        await run(issue)
        guard let mine, case .shown(let address) = gone else { return gone }
        let replaced = visit?.id == mine ? visit?.replaced : nil
        if visit?.id == mine { visit = nil }
        guard mine == navigation else { return .nowhere }
        let shown = replaced ?? address
        self.address = shown
        // a fragment is kept as written (encoded) in the address, and pointed at decoded
        if let replaced { parsed = (try? await room.ask { try $0.parseAddress(replaced) }) ?? [:] }
        if let fragment = parsed["fragment"]?.string, mine == navigation { point(at: fragment) }
        return .shown(shown)
    }
}

/// An address being followed: its navigation's number, the query it carries, and where
/// what it showed really is, if its effect said.
struct Visit {
    let id: Int
    let query: [String: String]
    var replaced: String?
    /// When it began: what a drawing it ends with is timed from (`RequestLog.drawn`).
    let started = ContinuousClock.now
}

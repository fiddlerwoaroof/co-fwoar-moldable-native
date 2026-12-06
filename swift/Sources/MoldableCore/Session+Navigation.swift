import Foundation

// MARK: - Addresses: following them, back and forward

extension Session {
    private static let addressCore = try? Core()

    var historyState: JSON {
        [
            "address": address.map(JSON.string) ?? .null,
            "back": .array(backList.map(JSON.string)),
            "forward": .array(forwardList.map(JSON.string)),
        ]
    }

    @discardableResult
    func applyHistory(from base: JSON, op: JSON) -> JSON? {
        guard let next = try? core.historyStep(state: base, op: op) else { return nil }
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
        guard let parsed = try? core.parseAddress(href) else { return false }
        if parsed["external"]?.bool == true { return false }
        if let anchor = parsed["anchor"]?.string {
            point(at: anchor)
            return true
        }
        guard let shownAt = parsed["shown"]?.string else { return false }
        let before = historyState
        guard let shown = await go(to: shownAt) else { return true }
        applyHistory(from: before, op: ["op": "visit", "to": .string(shown)])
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

    /// Encode a state map as a canonical query string via the portable core.
    public func stateQuery(_ state: JSON? = nil) -> String {
        (try? core.stateQuery(state ?? self.state)) ?? ""
    }

    /// An address's query as {name: value}, decoded by `co.fwoar.moldable-native.loop/parse-address`.
    static func queryItems(of address: String, using core: Core? = nil) -> [String: String] {
        guard let active = core ?? addressCore,
            let query = (try? active.parseAddress(address))?["query"]?.object
        else { return [:] }
        return query.compactMapValues(\.string)
    }

    /// Back to the address shown before this one -> whether there was one.
    @discardableResult
    public func goBack() async -> Bool {
        guard let step = try? core.historyStep(state: historyState, op: ["op": "back"]),
            let previous = step["target"]?.string
        else { return false }
        backList = (step["back"]?.array ?? []).compactMap(\.string)
        forwardList = (step["forward"]?.array ?? []).compactMap(\.string)
        if let shown = await go(to: previous) { address = shown }
        return true
    }

    /// Forward to the address gone back from -> whether there was one.
    @discardableResult
    public func goForward() async -> Bool {
        guard let step = try? core.historyStep(state: historyState, op: ["op": "forward"]),
            let next = step["target"]?.string
        else { return false }
        backList = (step["back"]?.array ?? []).compactMap(\.string)
        forwardList = (step["forward"]?.array ?? []).compactMap(\.string)
        if let shown = await go(to: next) { address = shown }
        return true
    }

    /// Show what an address shows (a path, and a fragment to point at), by the route
    /// table: it becomes the address shown. -> the final address shown, or nil when
    /// nothing was run or a later navigation overtook this one.
    @discardableResult
    private func go(to shownAt: String) async -> String? {
        if frame == nil, let frameName { await loadFrame(frameName) }
        guard let parsed = try? core.parseAddress(shownAt),
            parsed["external"]?.bool != true,
            let path = parsed["path"]?.string
        else { return nil }
        // before any UI is shown, the frame's own command table (its router's commands)
        guard let frame, let table = commandTable else {
            notice = "no route table to follow \(shownAt) by"
            return nil
        }
        do {
            guard let command = try core.address(table: table, frame: frame, path: path) else {
                notice = "nothing is at \(path)"
                return nil
            }
            navigation += 1
            let mine = navigation
            visit = Visit(
                id: mine,
                query: (parsed["query"]?.object ?? [:]).compactMapValues(\.string))
            await run(command, table: table, fromAddress: true)
            let replaced = visit?.id == mine ? visit?.replaced : nil
            if visit?.id == mine { visit = nil }
            guard mine == navigation else { return nil }
            let shown = replaced ?? shownAt
            address = shown
            // a fragment is kept as written (encoded) in the address, and pointed at decoded
            let finalParsed = replaced == nil ? parsed : (try? core.parseAddress(shown))
            if let fragment = finalParsed?["fragment"]?.string {
                point(at: fragment)
            }
            return shown
        } catch {
            notice = plainly(error)
            return nil
        }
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

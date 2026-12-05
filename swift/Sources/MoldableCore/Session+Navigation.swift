import Foundation

// MARK: - Addresses: following them, back and forward

extension Session {
    /// Follow a link in what is drawn: an address inside the application goes through
    /// its route table to the command it runs, through the one loop (as the browser's
    /// router does), and becomes the address shown, the one before it kept to go back
    /// to; a link to a place in what is shown (`#id`) is pointed at, nothing run.
    /// -> false for an address outside the application (the host opens it).
    @discardableResult
    public func follow(_ href: String) async -> Bool {
        if href.hasPrefix("#") {
            point(at: String(href.dropFirst()).removingPercentEncoding ?? String(href.dropFirst()))
            return true
        }
        guard let url = URL(string: href, relativeTo: URL(string: "app:/")) else { return false }
        if let scheme = URL(string: href)?.scheme, scheme != "app" { return false }
        let path = url.path.isEmpty ? "/" : url.path
        let shownAt = path + (url.query.map { "?" + $0 } ?? "") + (url.fragment.map { "#" + $0 } ?? "")
        let previous = address
        guard await go(to: shownAt) else { return true }
        // a step from the address shown before to the one shown now (which an effect may
        // have put in place of the one followed)
        if let previous, previous != address {
            backList.append(previous)
            forwardList = []
        } else if previous == nil, backList.last == address {
            // from what had no address (an answer coming in) back to where it was asked
            // from: that is no step back to itself
            backList.removeLast()
        }
        return true
    }

    /// Where what an effect showed is, said by the effect. Following an address, the
    /// address becomes this one with no step of its own in the history (as the browser's
    /// `history.replaceState`: a note's address, `/ann:<id>`, is its page's at the note).
    /// Otherwise — a command with no route showed it (an object inspected, a question
    /// asked) — it is a step: the address before it kept to go back to, and this one, or
    /// none where what is shown has no address of its own (an answer coming in).
    public func shown(at shownAt: String?) {
        if visit?.id == navigation {
            if let shownAt { visit?.replaced = shownAt }
            return
        }
        placedAt = navigation
        if let address, address != shownAt {
            backList.append(address)
            forwardList = []
        }
        address = shownAt
    }

    /// The query of the address being followed ({name: value}, decoded): the state a UI's
    /// address carries (`/ui/inspect?path=…`), as the browser reads it. Empty outside a
    /// navigation, and to one overtaken.
    public var query: [String: String] { visit?.id == navigation ? visit?.query ?? [:] : [:] }

    /// The state the address being followed carries in its query, for a UI shown by it.
    public var queryState: JSON { .object(query.mapValues { .string($0) }) }

    /// An address's query as {name: value}, decoded as the browser's URLSearchParams
    /// writes it (a space as `+`, or as `%20`); a name given twice, its last value.
    static func queryItems(of address: String) -> [String: String] {
        func decoded(_ s: String) -> String {
            let spaced = s.replacingOccurrences(of: "+", with: " ")
            return spaced.removingPercentEncoding ?? spaced
        }
        return Dictionary(
            (URLComponents(string: address)?.percentEncodedQueryItems ?? []).map { (decoded($0.name), decoded($0.value ?? "")) },
            uniquingKeysWith: { _, last in last })
    }

    /// A UI's own address with its state (`/ui/<name>?k=v`), as the browser writes it.
    public static func address(ui name: String, state: [String: String]) -> String {
        var c = URLComponents()
        c.path = "/ui/" + name
        if !state.isEmpty { c.queryItems = state.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return c.string ?? "/ui/" + name
    }

    /// Back to the address shown before this one -> whether there was one.
    @discardableResult
    public func goBack() async -> Bool {
        guard let previous = backList.popLast() else { return false }
        if let address { forwardList.append(address) }
        await go(to: previous)
        return true
    }

    /// Forward to the address gone back from -> whether there was one.
    @discardableResult
    public func goForward() async -> Bool {
        guard let next = forwardList.popLast() else { return false }
        if let address { backList.append(address) }
        await go(to: next)
        return true
    }

    /// Show what an address shows (a path, and a fragment to point at), by the route
    /// table: it becomes the address shown. -> whether something was run.
    @discardableResult
    private func go(to shownAt: String) async -> Bool {
        if frame == nil, let frameName { await loadFrame(frameName) }
        guard let url = URL(string: shownAt, relativeTo: URL(string: "app:/")) else { return false }
        let path = (url.path.isEmpty ? "/" : url.path)
        // before any UI is shown, the frame's own command table (its router's commands)
        guard let frame, let table = commandTable else {
            notice = "no route table to follow \(shownAt) by"
            return false
        }
        do {
            guard let command = try core.address(table: table, frame: frame, path: path) else {
                notice = "nothing is at \(path)"
                return false
            }
            navigation += 1
            let mine = navigation
            visit = Visit(
                id: mine,
                query: Session.queryItems(of: shownAt))
            await run(command, table: table, fromAddress: true)
            let replaced = visit?.id == mine ? visit?.replaced : nil
            if visit?.id == mine { visit = nil }
            guard mine == navigation else { return false }
            let shown = replaced ?? shownAt
            address = shown
            // a fragment is kept as written (encoded) in the address, and pointed at decoded
            if let fragment = URL(string: shown, relativeTo: URL(string: "app:/"))?.fragment {
                point(at: fragment.removingPercentEncoding ?? fragment)
            }
            return true
        } catch {
            notice = plainly(error)
            return false
        }
    }
}

/// An address being followed: its navigation's number, the query it carries, and where
/// what it showed really is, if its effect said.
struct Visit {
    let id: Int
    let query: [String: String]
    var replaced: String?
}

import Foundation
import Network
import os

/// Something a tree reaches that the reader may open next: a UI and the state it would be
/// shown in, as `Session.show` is given them, and why the application thinks so.
public struct AheadCandidate: Hashable, Sendable {
    public var name: String
    public var state: JSON
    /// The application's reason (the wiki's: shown, links, backlinks, related, category),
    /// for the log.
    public var why: String

    public init(name: String, state: JSON = [:], why: String = "") {
        self.name = name
        self.state = state
        self.why = why
    }

    /// What it is kept under: a UI in a state, as a tree is asked for.
    var key: String { Ahead.key(name, state) }
}

/// Fetching ahead: what drawing the trees the shown tree reaches needs, asked for after
/// the tree is drawn, so the next one tapped is drawn at once when it is tapped. Where
/// the session draws from its copy (`Session.drawsFirst`, a copy kept) and the
/// application says what that needs (`prefetch`: the wiki's pages' texts, in one
/// request), that is fetched, and the device draws the tree itself; else the server's
/// pane trees are.
///
/// The framework offers the hook and nothing else: `candidates` is the application's,
/// and gives what a tree reaches in the application's order (the wiki's core ranks by
/// the graph). With none set, nothing is fetched ahead.
///
/// - `width` trees are asked for at a time, `limit` at most for one tree shown, and no
///   more once `budget` bytes of trees have come for it (their JSON, as sent before any
///   compression) — a quarter of that where the connection is relayed or the network
///   says it is expensive (cellular, a hotspot), nothing in Low Data Mode
///   (`conditions`).
/// - A navigation drops what is still on its way and what was fetched and not taken.
/// - A tree fetched ahead and then gone to is shown at once (or drawn at once from the
///   copy, what it needs fetched); the server is still asked for it, and its answer takes
///   the place of the one shown only where it differs (`Session.fetchDocument`).
/// - What was fetched, what was used and how often a navigation found its tree at hand
///   is counted (`stats`) and logged (subsystem co.fwoar.moldable, category ahead).
@MainActor
public final class Ahead {
    /// What a tree reaches, the likeliest first: the application's.
    public var candidates: (@MainActor @Sendable (Session, PaneTree) async -> [AheadCandidate])?
    /// Bytes of trees fetched ahead for one tree shown, on an open network.
    public var budget = 400_000
    /// How many are asked for at a time.
    public var width = 2
    /// How many at most for one tree shown.
    public var limit = 6
    /// How many at most for one tree shown where what is fetched is what drawing them
    /// needs (`prefetch`), all in one request.
    public var readyLimit = 12
    /// What drawing these on the device needs, fetched into the application's copy, within
    /// the bytes still allowed -> the bytes that came, or nil where the server did not
    /// answer: the application's (the wiki's: the pages' texts). With none, or no copy to
    /// draw from, the server's trees are fetched.
    public var prefetch: (@MainActor @Sendable (Session, [AheadCandidate], _ allowance: Int) async -> Int?)?
    /// What the network allows now: read as each fetch begins.
    public var conditions: @MainActor @Sendable () -> Conditions = { Ahead.observed() }

    public enum Conditions: Sendable, Equatable {
        /// The whole budget.
        case open
        /// A quarter of it: a relayed connection, or a network that says it is expensive.
        case narrow
        /// Nothing: Low Data Mode.
        case closed
    }

    public struct Stats: Sendable, Equatable {
        /// Navigations to a tree, while the application gave candidates.
        public var navigations = 0
        /// Of them, those whose tree had been fetched ahead.
        public var hits = 0
        /// Trees fetched ahead, and their bytes.
        public var fetched = 0
        public var bytes = 0
        /// Navigations drawn at once from the copy, before the server answered (whether or
        /// not what they needed was fetched ahead), and of them those the server's tree
        /// then replaced (it differed: the copy older than the server, or lacking a text).
        public var drawnFirst = 0
        public var replaced = 0
        /// Navigations that found their tree at hand, of all: nil before the first.
        public var hitRate: Double? { navigations == 0 ? nil : Double(hits) / Double(navigations) }
    }

    public private(set) var stats = Stats()

    /// The trees fetched ahead of what is shown, by key.
    private var kept: [String: PaneTree] = [:]
    /// What was made ready to draw on the device (`prefetch`), by key.
    private var readied: Set<String> = []
    private var onTheirWay: Set<String> = []
    private var task: Task<Void, Never>?
    private var spent = 0
    /// Which tree shown the fetching is for: an answer to an earlier one is dropped.
    private var epoch = 0

    static let logger = Logger(subsystem: "co.fwoar.moldable", category: "ahead")

    public init() {}

    nonisolated static func key(_ name: String, _ state: JSON) -> String { name + "\n" + state.serialized }

    /// The bytes allowed for one tree shown, as the network is now.
    var allowance: Int {
        switch conditions() {
        case .open: return budget
        case .narrow: return budget / 4
        case .closed: return 0
        }
    }

    /// A navigation to a UI in a state: what is on its way is dropped, and so is what
    /// was fetched — but for the tree gone to, which is handed over if it is there.
    func take(name: String, state: JSON) -> PaneTree? {
        task?.cancel()
        task = nil
        epoch += 1
        let key = Ahead.key(name, state)
        let found = kept[key]
        let ready = readied.contains(key)
        let had = kept.count + readied.count
        kept = [:]
        readied = []
        onTheirWay = []
        spent = 0
        guard candidates != nil else { return nil }
        stats.navigations += 1
        if found != nil || ready { stats.hits += 1 }
        let rate = stats.hitRate.map { String(format: "%.0f%%", $0 * 100) } ?? "-"
        let what = "\(found == nil && !ready ? "miss" : "hit") \(name) \(state.serialized.prefix(80)) · \(had) at hand"
        let total = "\(stats.hits)/\(stats.navigations) (\(rate)) · fetched \(stats.fetched) trees, \(stats.bytes)B"
        Self.logger.info("\(what, privacy: .public) · \(total, privacy: .public)")
        return found
    }

    /// Fetch ahead what `tree`, now shown, reaches.
    func begin(from tree: PaneTree, shown: String, in session: Session) {
        guard let candidates else { return }
        task?.cancel()
        let mine = epoch
        task = Task { [weak self, weak session] in
            let ranked = if let session { await candidates(session, tree) } else { [AheadCandidate]() }
            guard let self, let session else { return }
            // what the device needs to draw them is asked for all at once, and of more of
            // them (`readyLimit`): it is a fraction of their trees
            let readying = self.readies(in: session)
            let list = Array(ranked.filter { $0.key != shown }.prefix(readying ? self.readyLimit : self.limit))
            let width = readying ? max(1, list.count) : max(1, self.width)
            var next = 0
            while next < list.count, !Task.isCancelled {
                guard self.epoch == mine, self.spent < self.allowance else { return }
                let chunk = list[next..<min(next + width, list.count)].filter {
                    self.kept[$0.key] == nil && !self.readied.contains($0.key) && !self.onTheirWay.contains($0.key)
                }
                next += width
                if chunk.isEmpty { continue }
                guard await self.fetch(chunk, epoch: mine, in: session) else { return }
            }
        }
    }

    /// Fetch one ahead of the rest, now: a link the pointer rests on or a finger holds.
    public func anticipate(_ candidate: AheadCandidate, in session: Session) {
        guard candidates != nil, kept[candidate.key] == nil, !readied.contains(candidate.key), !onTheirWay.contains(candidate.key),
            spent < allowance
        else { return }
        let mine = epoch
        // on its way from now: resting on it again asks nothing more
        onTheirWay.insert(candidate.key)
        Task { [weak self, weak session] in
            guard let self, let session else { return }
            _ = await self.fetch([candidate], epoch: mine, in: session)
        }
    }

    /// Ask for these together -> false where the server did not answer for one (nothing
    /// more is asked for this tree) or the fetching was overtaken.
    /// Whether what is fetched for `session` is what drawing needs, not trees.
    func readies(in session: Session) -> Bool { prefetch != nil && session.drawsFirst && session.hasGraph }

    private func fetch(_ chunk: [AheadCandidate], epoch mine: Int, in session: Session) async -> Bool {
        if let prefetch, readies(in: session) {
            return await ready(chunk, by: prefetch, epoch: mine, in: session)
        }
        let transport = session.transport
        chunk.forEach { onTheirWay.insert($0.key) }
        let got = await withTaskGroup(of: (AheadCandidate, PaneTree?, Int).self) { group in
            for candidate in chunk {
                group.addTask {
                    let tree = try? await transport.panes(name: candidate.name, state: candidate.state)
                    return (candidate, tree, tree?.json.serialized.utf8.count ?? 0)
                }
            }
            var out: [(AheadCandidate, PaneTree?, Int)] = []
            for await answer in group { out.append(answer) }
            return out
        }
        guard epoch == mine, !Task.isCancelled else { return false }
        var answered = true
        for (candidate, tree, bytes) in got {
            onTheirWay.remove(candidate.key)
            guard let tree else {
                answered = false
                continue
            }
            kept[candidate.key] = tree
            spent += bytes
            stats.fetched += 1
            stats.bytes += bytes
            session.keep(candidate.name, tree)
            let what = "fetched \(candidate.name) \(candidate.state.serialized.prefix(80)) · \(candidate.why)"
            Self.logger.info("\(what, privacy: .public) · \(bytes)B · \(self.spent)/\(self.allowance)B")
        }
        return answered
    }

    /// What drawing `chunk` needs fetched into the application's copy, together.
    private func ready(
        _ chunk: [AheadCandidate], by prefetch: (Session, [AheadCandidate], Int) async -> Int?, epoch mine: Int,
        in session: Session
    ) async -> Bool {
        chunk.forEach { onTheirWay.insert($0.key) }
        let bytes = await prefetch(session, chunk, max(0, allowance - spent))
        chunk.forEach { onTheirWay.remove($0.key) }
        // (what came is kept in the copy whatever happened meanwhile: only the counting is this tree's)
        guard epoch == mine, !Task.isCancelled, let bytes else { return false }
        readied.formUnion(chunk.map(\.key))
        spent += bytes
        stats.fetched += chunk.count
        stats.bytes += bytes
        let what = chunk.map { "\($0.name) \($0.state.serialized.prefix(60)) · \($0.why)" }.joined(separator: "; ")
        Self.logger.info("readied \(what, privacy: .public) · \(bytes)B · \(self.spent)/\(self.allowance)B")
        return true
    }

    /// A navigation drawn at once from the copy (`replaced`: the server's tree then took its
    /// place), counted and logged.
    func drewFirst(_ name: String, replaced: Bool) {
        stats.drawnFirst += 1
        if replaced { stats.replaced += 1 }
        let how = replaced ? "the server's differed" : "the server's the same"
        let so = "\(stats.drawnFirst) so, \(stats.replaced) replaced"
        Self.logger.info("drawn first from the copy: \(name, privacy: .public) · \(how, privacy: .public) · \(so, privacy: .public)")
    }

    // MARK: - The network

    private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "co.fwoar.moldable.ahead.path"))
        return monitor
    }()

    /// What the system and the carrier say of the network: Low Data Mode closes it; a
    /// network marked expensive, or a connection the last request found relayed, narrows it.
    public static func observed() -> Conditions {
        let path = monitor.currentPath
        if path.isConstrained { return .closed }
        if path.isExpensive { return .narrow }
        if RequestLog.recent.last(where: { $0.route != nil })?.route == "relay" { return .narrow }
        return .open
    }
}

extension PaneTree {
    /// Whether this is the drawing `other` is — how a tree shown before the server's
    /// answer (drawn by the core from the copy, or fetched ahead) is told from the
    /// server's: all of a tree but what came with it (`extras`, `source`), which an
    /// answer may carry or leave out, and but the panes' uids and tokens, which only a
    /// server that keeps output records says (`drawing`). Compared as values, the whole
    /// tree: equal trees compare equal whoever drew them, so nothing is drawn again for
    /// one that is the same.
    func sameDrawing(as other: PaneTree) -> Bool {
        title == other.title && state == other.state && table == other.table
            && problems == other.problems && regions == other.regions && drawing == other.drawing
    }

    /// The root as any drawer draws it: without the uids and tokens a server that keeps
    /// output records gives each pane it can keep (`held`).
    var drawing: JSON? {
        func strip(_ x: JSON) -> JSON {
            switch x {
            case .object(var o):
                if o["token"] != nil {
                    o["token"] = nil
                    o["uid"] = nil
                }
                for (k, v) in o where !PaneTree.neverPanes.contains(k) {
                    switch v {
                    case .object, .array: o[k] = strip(v)
                    default: break
                    }
                }
                return .object(o)
            case .array(let a): return .array(a.map(strip))
            default: return x
            }
        }
        // (a tree that says no tokens is its own drawing)
        return tokens == nil ? root : root.map(strip)
    }
}

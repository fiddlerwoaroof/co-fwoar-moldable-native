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

/// Fetching ahead: the server's pane trees for what the shown tree reaches, asked for
/// after the tree is drawn, so the next one tapped is at hand when it is tapped.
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
/// - A tree fetched ahead and then gone to is shown at once; the server is still asked
///   for it, and its answer takes the place of the one shown only where it differs
///   (`Session.fetchDocument`).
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
        /// Navigations that found their tree at hand, of all: nil before the first.
        public var hitRate: Double? { navigations == 0 ? nil : Double(hits) / Double(navigations) }
    }

    public private(set) var stats = Stats()

    /// The trees fetched ahead of what is shown, by key.
    private var kept: [String: PaneTree] = [:]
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
        let found = kept[Ahead.key(name, state)]
        let had = kept.count
        kept = [:]
        onTheirWay = []
        spent = 0
        guard candidates != nil else { return nil }
        stats.navigations += 1
        if found != nil { stats.hits += 1 }
        let rate = stats.hitRate.map { String(format: "%.0f%%", $0 * 100) } ?? "-"
        let what = "\(found == nil ? "miss" : "hit") \(name) \(state.serialized.prefix(80)) · \(had) at hand"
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
            guard let limit = self?.limit else { return }
            let list = Array(ranked.filter { $0.key != shown }.prefix(limit))
            var next = 0
            while next < list.count, !Task.isCancelled {
                guard let self, let session, self.epoch == mine, self.spent < self.allowance else { return }
                let chunk = list[next..<min(next + max(1, self.width), list.count)].filter {
                    self.kept[$0.key] == nil && !self.onTheirWay.contains($0.key)
                }
                next += max(1, self.width)
                if chunk.isEmpty { continue }
                guard await self.fetch(chunk, epoch: mine, in: session) else { return }
            }
        }
    }

    /// Fetch one ahead of the rest, now: a link the pointer rests on or a finger holds.
    public func anticipate(_ candidate: AheadCandidate, in session: Session) {
        guard candidates != nil, kept[candidate.key] == nil, !onTheirWay.contains(candidate.key), spent < allowance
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
    private func fetch(_ chunk: [AheadCandidate], epoch mine: Int, in session: Session) async -> Bool {
        let transport = session.transport
        chunk.forEach { onTheirWay.insert($0.key) }
        let got = await withTaskGroup(of: (AheadCandidate, PaneTree?).self) { group in
            for candidate in chunk {
                group.addTask { (candidate, try? await transport.panes(name: candidate.name, state: candidate.state)) }
            }
            var out: [(AheadCandidate, PaneTree?)] = []
            for await answer in group { out.append(answer) }
            return out
        }
        guard epoch == mine, !Task.isCancelled else { return false }
        var answered = true
        for (candidate, tree) in got {
            onTheirWay.remove(candidate.key)
            guard let tree else {
                answered = false
                continue
            }
            let bytes = tree.json.serialized.utf8.count
            kept[candidate.key] = tree
            spent += bytes
            stats.fetched += 1
            stats.bytes += bytes
            if let source = tree.source { try? session.cache?.saveSource(candidate.name, source) }
            session.received?(candidate.name, tree)
            let what = "fetched \(candidate.name) \(candidate.state.serialized.prefix(80)) · \(candidate.why)"
            Self.logger.info("\(what, privacy: .public) · \(bytes)B · \(self.spent)/\(self.allowance)B")
        }
        return answered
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
    /// Whether this is the drawing `other` is: all of a tree but what came with it
    /// (`extras`, `source`), which an answer may carry or leave out.
    func sameDrawing(as other: PaneTree) -> Bool {
        title == other.title && root == other.root && state == other.state && table == other.table
            && problems == other.problems && regions == other.regions
    }
}

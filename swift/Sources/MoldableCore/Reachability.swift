import Foundation
import Network
import os

/// Whether the server answers, learnt from the requests made anyway — never by asking
/// whether it does: nothing pings it, and nothing checks before a request
/// (facts#6191e5bc). A request the carrier could not get an answer to marks it out of
/// reach; until a while has passed, a request that only reads is refused at once
/// (`Waiting`) rather than sent to wait out the carrier's own time limit, and the session
/// draws from its copy. The while doubles with each failure in a row (`first`, up to
/// `longest`); any answer — whatever its status: a refusal is the server answering —
/// and a change of the device's network (`NWPathMonitor`: Wi-Fi joined, cellular back)
/// clear it. A write is always sent: it is the person's own act, and it is told why if
/// it fails. (A read asked by POST — a tree for the panes held, what applies — is named
/// by its path: `BackoffExchange.posted`.)
public final class Reachability: Sendable {
    /// The request refused without being sent: the server did not answer a moment ago.
    public struct Waiting: Error, CustomStringConvertible {
        public let seconds: Int
        public var description: String {
            "the server didn't answer a moment ago; this device will try it again in \(seconds) s"
        }
    }

    public static let first: Duration = .seconds(1)
    public static let longest: Duration = .seconds(60)

    struct State {
        var failures = 0
        var until: ContinuousClock.Instant?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let back = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    private let clock: @Sendable () -> ContinuousClock.Instant
    private let monitor: NWPathMonitor?
    static let logger = Logger(subsystem: "co.fwoar.moldable", category: "reachability")

    /// `watching`: clear what was learnt when the device's network changes (the system's
    /// path monitor; off in tests). `clock`: the time, for tests.
    public init(watching: Bool = true, clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.clock = clock
        if watching {
            let monitor = NWPathMonitor()
            self.monitor = monitor
            let (state, back) = (state, back)
            let seen = OSAllocatedUnfairLock(initialState: false)
            monitor.pathUpdateHandler = { path in
                // (the first update is the network as it is: nothing changed)
                let before = seen.withLock { s -> Bool in
                    defer { s = true }
                    return s
                }
                guard before, path.status == .satisfied else { return }
                state.withLock { $0 = State() }
                Reachability.logger.info("the network changed: the server will be asked again")
                back.withLock { $0 }?()
            }
            monitor.start(queue: DispatchQueue(label: "co.fwoar.moldable.reachability"))
        } else {
            monitor = nil
        }
    }

    deinit { monitor?.cancel() }

    /// Told when the device's network has changed: what waits to be sent may go.
    func whenBack(_ body: @escaping @Sendable () -> Void) { back.withLock { $0 = body } }

    /// Whether the server is taken to answer now: no failure is standing.
    public var reachable: Bool { state.withLock { s in s.until.map { clock() >= $0 } ?? true } }

    /// Refuse a request that only reads while a failure stands -> throws `Waiting`.
    func admit(_ request: URLRequest, posted: Set<String> = []) throws {
        // (what the outbox asks before it writes goes as a write does)
        guard Self.reads(request, posted: posted), !OutboxRequest.isOne else { return }
        let now = clock()
        if let left = state.withLock({ s -> Duration? in s.until.flatMap { now < $0 ? $0 - now : nil } }) {
            throw Waiting(seconds: max(1, Int(left.components.seconds)))
        }
    }

    /// An answer came: whatever stood is cleared.
    func answered() {
        let had = state.withLock { s -> Bool in
            defer { s = State() }
            return s.failures > 0
        }
        if had { Self.logger.info("the server answered again") }
    }

    /// No answer came: the server is out of reach for `first`, doubled for each failure
    /// before it in a row, up to `longest`.
    func failed() {
        let now = clock()
        let wait = state.withLock { s -> Duration in
            s.failures += 1
            let wait = min(Self.longest, Self.first * Int(pow(2.0, Double(min(s.failures - 1, 16)))))
            s.until = now + wait
            return wait
        }
        Self.logger.info("the server didn't answer: not asked again for \(wait.components.seconds) s")
    }

    /// Forget what was learnt (the network changed, or a person asked to try again).
    public func reset() { state.withLock { $0 = State() } }

    /// Whether a request only reads: a GET or HEAD, or a POST to one of `posted`.
    static func reads(_ request: URLRequest, posted: Set<String> = []) -> Bool {
        ["GET", "HEAD"].contains((request.httpMethod ?? "GET").uppercased())
            // (by its end: a server may be served under a path of its own)
            || request.url.map { url in posted.contains { url.path.hasSuffix($0) } } == true
    }

    /// Whether an error says no answer came (the carrier failed), not that one came and was
    /// cut short or malformed, nor that the asker gave up.
    static func unanswered(_ error: Error) -> Bool {
        switch error {
        case is CancellationError, is Waiting, is HTTP1.Malformed, is Gzip.Malformed: return false
        case let url as URLError: return url.code != .cancelled
        default: return true
        }
    }
}

/// A carrier that learns whether the server answers from the requests it carries
/// (`Reachability`), and refuses a read at once while the server is taken to be out of
/// reach — so nothing waits on a carrier's time limit (25 s to make a connection over
/// Iroh, a minute over URLSession) a request ago found the server would not meet.
public struct BackoffExchange: HTTPExchange {
    public let inner: any HTTPExchange
    public let reachability: Reachability
    /// The paths a read is asked of by POST (its body too long for an address): the
    /// framework's, and those an application adds (the wiki's texts).
    public let posted: Set<String>
    public static let frameworkPosted: Set<String> = ["/api/ui-panes", "/api/ui-records", "/api/ui-view", "/api/ui-applicable"]

    public init(inner: any HTTPExchange, reachability: Reachability = Reachability(), posted: Set<String> = []) {
        self.inner = inner
        self.reachability = reachability
        self.posted = Self.frameworkPosted.union(posted)
    }

    private func carried<T>(_ request: URLRequest, _ body: () async throws -> T) async throws -> T {
        try reachability.admit(request, posted: posted)
        do {
            let out = try await body()
            reachability.answered()
            return out
        } catch {
            if Reachability.unanswered(error) { reachability.failed() } else if !(error is CancellationError) { reachability.answered() }
            throw error
        }
    }

    public func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        try await carried(request) { try await inner.send(request) }
    }

    public func respond(_ request: URLRequest) async throws -> HTTPAnswer {
        try await carried(request) { try await inner.respond(request) }
    }

    public func lines(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>) {
        try await carried(request) { try await inner.lines(request) }
    }

    public func arriving(_ request: URLRequest) async throws -> HTTPArriving {
        try await carried(request) { try await inner.arriving(request) }
    }

    /// Readied only while the server is taken to answer: warming is not a way of asking
    /// whether it does.
    public func warm() async {
        guard reachability.reachable else { return }
        await inner.warm()
    }

    public func close() async { await inner.close() }
}

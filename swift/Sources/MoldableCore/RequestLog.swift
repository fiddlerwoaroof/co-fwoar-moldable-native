import Foundation
import os

/// One request as the carrier that sent it measured it: how long it waited, how much
/// of that the server says it spent (its Server-Timing), and over what path. What tells
/// a slow network from a slow server, and a relayed connection from a direct one.
public struct RequestTiming: Sendable, Equatable {
    public var method: String
    /// The request's path (no query).
    public var path: String
    public var status: Int
    /// The answer's size, in bytes.
    public var bytes: Int
    /// Milliseconds from asking to the answer read whole.
    public var total: Double
    /// Milliseconds spent making the connection, where this request made it.
    public var connecting: Double?
    /// The server's own account (its Server-Timing header): name -> milliseconds.
    public var server: [String: Double]
    /// The path the connection took — "direct" or "relay" — where the carrier knows.
    public var route: String?
    /// The connection's round-trip time, in milliseconds, where the carrier knows.
    public var rtt: Double?
    /// The connection's congestion window, in bytes, where the carrier knows: how much
    /// may be in flight unacknowledged (small on a new connection, so a large answer
    /// on it waits on round trips).
    public var window: Int?
    /// What was asked for, beyond the path (a UI's state), shortened.
    public var detail: String?

    public init(
        method: String, path: String, status: Int, bytes: Int, total: Double, connecting: Double? = nil,
        server: [String: Double] = [:], route: String? = nil, rtt: Double? = nil, window: Int? = nil,
        detail: String? = nil
    ) {
        self.method = method
        self.path = path
        self.status = status
        self.bytes = bytes
        self.total = total
        self.connecting = connecting
        self.server = server
        self.route = route
        self.rtt = rtt
        self.window = window
        self.detail = detail
    }

    /// The line logged for it.
    public var line: String {
        var parts = ["\(method) \(path)\(detail.map { " \($0)" } ?? "") \(status) \(bytes)B \(Self.ms(total))"]
        if let connecting { parts.append("connecting \(Self.ms(connecting))") }
        for (name, ms) in server.sorted(by: { $0.key < $1.key }) { parts.append("server \(name) \(Self.ms(ms))") }
        if let route { parts.append(route) }
        if let rtt { parts.append("rtt \(Self.ms(rtt))") }
        if let window { parts.append("window \(window)B") }
        return parts.joined(separator: " · ")
    }

    static func ms(_ x: Double) -> String { String(format: "%.1fms", locale: Locale(identifier: "en_US_POSIX"), x) }
}

/// The requests made lately, as their carriers timed them: logged (subsystem
/// co.fwoar.moldable, category requests — Console, or `log stream`) and kept, the last
/// `capacity`, for a view to show.
public enum RequestLog {
    public static let capacity = 200
    static let logger = Logger(subsystem: "co.fwoar.moldable", category: "requests")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: [RequestTiming] = []

    public static func record(_ timing: RequestTiming) {
        lock.withLock {
            kept.append(timing)
            if kept.count > capacity { kept.removeFirst(kept.count - capacity) }
        }
        logger.info("\(timing.line, privacy: .public)")
    }

    static let drawings = Logger(subsystem: "co.fwoar.moldable", category: "drawing")

    /// A tree drawn and shown (category drawing): how long asking for it took — the request
    /// (its own line, category requests) and decoding the answer; nil: drawn from the
    /// offline copy, the server not answering — how long until it was shown (the rest is
    /// keeping what came with it and answering its translators),
    /// and, where a tap or an address began it, how long since. Laying it out on screen
    /// comes after, and is not in it.
    public static func drawn(_ name: String, state: JSON, fetch: Double?, total: Double, sinceTap: Double?) {
        var parts = ["drawn \(name) \(state.serialized.prefix(80))"]
        parts.append(fetch.map { "fetch \(RequestTiming.ms($0))" } ?? "from the copy")
        parts.append("shown \(RequestTiming.ms(total))")
        if let sinceTap { parts.append("since the tap \(RequestTiming.ms(sinceTap))") }
        drawings.info("\(parts.joined(separator: " · "), privacy: .public)")
    }

    /// The requests kept, the oldest first.
    public static var recent: [RequestTiming] { lock.withLock { kept } }

    /// A Server-Timing header's entries -> name -> milliseconds (an entry with no
    /// duration is left out).
    public static func serverTiming(_ header: String?) -> [String: Double] {
        guard let header else { return [:] }
        var out: [String: Double] = [:]
        for entry in header.split(separator: ",") {
            let fields = entry.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let name = fields.first, !name.isEmpty else { continue }
            for field in fields.dropFirst() where field.hasPrefix("dur=") {
                if let ms = Double(field.dropFirst(4)) { out[name] = ms }
            }
        }
        return out
    }

    /// What a request asked for beyond its path, for its line: the UI state it names (a
    /// pane tree's `state`), shortened; nil where it names none.
    public static func detail(of request: URLRequest) -> String? {
        guard let url = request.url,
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "state" })?.value,
            state != "{}"
        else { return nil }
        return state.count > 80 ? String(state.prefix(79)) + "…" : state
    }

    /// Milliseconds since `start`.
    public static func since(_ start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
}

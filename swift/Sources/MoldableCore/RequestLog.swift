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

    public init(
        method: String, path: String, status: Int, bytes: Int, total: Double, connecting: Double? = nil,
        server: [String: Double] = [:], route: String? = nil, rtt: Double? = nil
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
    }

    /// The line logged for it.
    public var line: String {
        var parts = ["\(method) \(path) \(status) \(bytes)B \(Self.ms(total))"]
        if let connecting { parts.append("connecting \(Self.ms(connecting))") }
        for (name, ms) in server.sorted(by: { $0.key < $1.key }) { parts.append("server \(name) \(Self.ms(ms))") }
        if let route { parts.append(route) }
        if let rtt { parts.append("rtt \(Self.ms(rtt))") }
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

    /// Milliseconds since `start`.
    public static func since(_ start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
}

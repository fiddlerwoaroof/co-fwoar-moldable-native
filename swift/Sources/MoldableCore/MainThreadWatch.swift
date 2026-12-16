import Foundation
import os

/// What ran on the main thread that should not have: calls into the core, large JSON read or
/// written, and the copy's files (noted only). Each is an interval in Instruments whichever thread it ran on
/// (subsystem co.fwoar.moldable, categories core and json); one on the main thread is
/// also noted here while somebody is watching (`watching`), so a test fails for it.
public enum MainThreadWatch {
    public struct Held: Sendable, Equatable, CustomStringConvertible {
        /// The core's call ("core panesJSON"), or "decode" or "encode".
        public let what: String
        public let milliseconds: Double
        /// The JSON's size in bytes; nil for a call into the core.
        public let bytes: Int?
        public var description: String {
            "\(what)\(bytes.map { " \($0)B" } ?? "") \(String(format: "%.1fms", milliseconds))"
        }
    }

    /// JSON of fewer bytes than this is nothing to wait on, and is neither timed nor noted.
    public static let large = 32 * 1024

    static let json = OSSignposter(subsystem: "co.fwoar.moldable", category: "json")

    private struct Noted {
        var watchers = 0
        var held: [Held] = []
    }
    private static let noted = OSAllocatedUnfairLock(initialState: Noted())

    /// What ran on the main thread while `body` did (whoever asked for it: two watching at
    /// once each see what the other's work did) -> what `body` gave, and that.
    @MainActor
    public static func watching<T>(_ body: @MainActor () async throws -> T) async rethrows -> (T, [Held]) {
        let from = noted.withLock { noted -> Int in
            noted.watchers += 1
            return noted.held.count
        }
        defer {
            noted.withLock { noted in
                noted.watchers -= 1
                if noted.watchers == 0 { noted.held = [] }
            }
        }
        let out = try await body()
        return (out, noted.withLock { Array($0.held[from...]) })
    }

    /// Note that `what` ran from `start` to now, where this is the main thread.
    static func note(_ what: String, since start: ContinuousClock.Instant, bytes: Int? = nil) {
        guard Thread.isMainThread else { return }
        let held = Held(what: what, milliseconds: RequestLog.since(start), bytes: bytes)
        noted.withLock { if $0.watchers > 0 { $0.held.append(held) } }
    }

    /// Read JSON, timed where it is large.
    static func decoding<T>(_ bytes: Int, _ read: () throws -> T) rethrows -> T {
        guard bytes >= large else { return try read() }
        let start = ContinuousClock.now
        let interval = json.beginInterval("decode", id: json.makeSignpostID(), "\(bytes) bytes")
        defer {
            json.endInterval("decode", interval)
            note("decode", since: start, bytes: bytes)
        }
        return try read()
    }

    /// Write JSON, noted where what came of it is large.
    static func encoding(_ write: () -> String) -> String {
        let start = ContinuousClock.now
        let interval = json.beginInterval("encode", id: json.makeSignpostID())
        let out = write()
        let bytes = out.utf8.count
        json.endInterval("encode", interval, "\(bytes) bytes")
        if bytes >= large { note("encode", since: start, bytes: bytes) }
        return out
    }
}

import CryptoKit
import Foundation

/// A carrier that keeps what it was sent and asks for it again by its version: a GET
/// answered with an ETag is kept on disk, and asked for next time with If-None-Match, so
/// an answer that has not changed — the frame, the listing, a page read before — costs
/// one round trip and no bytes (a 304, answered here from what was kept). Over a phone's
/// network an answer's size is most of its wait.
///
/// What is kept is keyed by the address and the authorization asked with (another
/// token may be answered otherwise). The last `capacity` answers are kept.
public struct RevalidatingExchange: HTTPExchange {
    public let inner: any HTTPExchange
    public let directory: URL
    public static let capacity = 400

    public init(inner: any HTTPExchange, directory: URL) {
        self.inner = inner
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let answer = try await respond(request)
        return (answer.status, answer.body)
    }

    public func respond(_ request: URLRequest) async throws -> HTTPAnswer {
        // a write; or a request that names its own version, or asks for its answer not to
        // be kept (what the asker keeps itself: the graph snapshot, in the copy)
        guard (request.httpMethod ?? "GET").uppercased() == "GET", let url = request.url,
            request.value(forHTTPHeaderField: "If-None-Match") == nil,
            request.value(forHTTPHeaderField: "Cache-Control")?.contains("no-store") != true
        else {
            return try await inner.respond(request)
        }
        let key = Self.key(url, request.value(forHTTPHeaderField: "Authorization"))
        let kept = load(key)
        var asked = request
        if let kept {
            asked.setValue(kept.etag, forHTTPHeaderField: "If-None-Match")
        }
        let answer = try await inner.respond(asked)
        if answer.status == 304, let kept {
            return HTTPAnswer(status: 200, headers: answer.headers, body: kept.body)
        }
        if answer.status == 200, let etag = answer.headers["etag"] {
            store(key, etag: etag, body: answer.body)
        }
        return answer
    }

    public func lines(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>) {
        try await inner.lines(request)
    }

    public func warm() async { await inner.warm() }

    // MARK: - What is kept

    static func key(_ url: URL, _ authorization: String?) -> String {
        let digest = SHA256.hash(data: Data((url.absoluteString + "\n" + (authorization ?? "")).utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func files(_ key: String) -> (etag: URL, body: URL) {
        (directory.appendingPathComponent(key + ".etag"), directory.appendingPathComponent(key + ".body"))
    }

    private func load(_ key: String) -> (etag: String, body: Data)? {
        let (etagFile, bodyFile) = files(key)
        guard let etag = try? String(contentsOf: etagFile, encoding: .utf8), !etag.isEmpty,
            let body = try? Data(contentsOf: bodyFile)
        else { return nil }
        return (etag, body)
    }

    /// The body written first, its version after: a version on disk always has its body.
    private func store(_ key: String, etag: String, body: Data) {
        let (etagFile, bodyFile) = files(key)
        try? FileManager.default.removeItem(at: etagFile)
        guard (try? body.write(to: bodyFile, options: OfflineCache.writing)) != nil else { return }
        try? Data(etag.utf8).write(to: etagFile, options: OfflineCache.writing)
        if Self.storing.withLock({ n -> Bool in
            n += 1
            return n % 32 == 0
        }) {
            prune()
        }
    }

    private static let storing = Locked(0)

    /// Down to `capacity` answers, the least lately written let go.
    func prune() {
        let fm = FileManager.default
        guard
            let names = try? fm.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let etags = names.filter { $0.pathExtension == "etag" }
        guard etags.count > Self.capacity else { return }
        let dated = etags.map { url in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        for (url, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(etags.count - Self.capacity) {
            try? fm.removeItem(at: url)
            try? fm.removeItem(at: url.deletingPathExtension().appendingPathExtension("body"))
        }
    }
}

/// A value behind a lock.
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&value) } }
}

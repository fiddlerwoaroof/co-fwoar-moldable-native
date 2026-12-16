import XCTest
import os

@testable import MoldableCore

/// An answer kept and asked for again by its version: sent once, then a 304 answered
/// from what was kept; a changed answer replaces it; a write is never kept or asked so.
final class RevalidatingTests: XCTestCase {
    /// A server that answers with a version, and 304 to a request that holds it.
    final class Server: HTTPExchange, @unchecked Sendable {
        var body = Data("{\"a\":1}".utf8)
        var asked: [String?] = []
        var etag: String { "\"v\(body.count)-\(body.hashValue & 0xffff)\"" }

        func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
            let answer = try await respond(request)
            return (answer.status, answer.body)
        }

        func respond(_ request: URLRequest) async throws -> HTTPAnswer {
            let held = request.value(forHTTPHeaderField: "If-None-Match")
            asked.append(held)
            if request.httpMethod == "POST" { return HTTPAnswer(status: 200, headers: ["etag": etag], body: body) }
            if held == etag { return HTTPAnswer(status: 304, headers: ["etag": etag], body: Data()) }
            return HTTPAnswer(status: 200, headers: ["etag": etag], body: body)
        }
    }

    func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("revalidating-\(UUID().uuidString)")
    }

    func testAnAnswerHeldIsAskedForByItsVersion() async throws {
        let server = Server()
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exchange = RevalidatingExchange(inner: server, directory: dir)
        let request = URLRequest(url: URL(string: "http://iroh/api/ui/shell?format=panes")!)

        let first = try await exchange.respond(request)
        XCTAssertEqual(first.status, 200)
        XCTAssertEqual(first.body, server.body)

        let second = try await exchange.respond(request)
        XCTAssertEqual(second.status, 200, "a 304 is answered from what was kept")
        XCTAssertEqual(second.body, server.body)
        XCTAssertEqual(server.asked, [nil, server.etag])

        server.body = Data("{\"a\":2}".utf8)
        let third = try await exchange.respond(request)
        XCTAssertEqual(third.body, Data("{\"a\":2}".utf8), "a changed answer is sent, and kept")
        let fourth = try await exchange.respond(request)
        XCTAssertEqual(fourth.body, Data("{\"a\":2}".utf8))
        XCTAssertEqual(server.asked.last, server.etag)

        // kept on disk: another exchange over the same directory (the next launch) has it
        let again = RevalidatingExchange(inner: server, directory: dir)
        _ = try await again.respond(request)
        XCTAssertEqual(server.asked.last, server.etag)
    }

    func testAWriteIsNeitherKeptNorAskedSo() async throws {
        let server = Server()
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exchange = RevalidatingExchange(inner: server, directory: dir)
        var post = URLRequest(url: URL(string: "http://iroh/api/reply")!)
        post.httpMethod = "POST"
        _ = try await exchange.respond(post)
        _ = try await exchange.respond(post)
        XCTAssertEqual(server.asked, [nil, nil])
    }

    func testWhatTheAskerKeepsItselfIsNotKeptAgain() async throws {
        let server = Server()
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exchange = RevalidatingExchange(inner: server, directory: dir)
        var request = URLRequest(url: URL(string: "http://iroh/graph.json")!)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        _ = try await exchange.respond(request)
        _ = try await exchange.respond(request)
        XCTAssertEqual(server.asked, [nil, nil])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }

    /// The snapshot asked for by the version the copy holds: unchanged, not sent again.
    func testTheSnapshotIsAskedForByItsVersion() async throws {
        let server = Server()
        let transport = HTTPTransport(base: URL(string: "http://iroh")!, exchange: server)
        let first = try await transport.snapshot(holding: nil)
        XCTAssertEqual(first.text, "{\"a\":1}")
        XCTAssertEqual(first.version, server.etag)
        let again = try await transport.snapshot(holding: first.version)
        XCTAssertNil(again.text, "unchanged")
        XCTAssertEqual(again.version, first.version)
        server.body = Data("{\"a\":2}".utf8)
        let changed = try await transport.snapshot(holding: first.version)
        XCTAssertEqual(changed.text, "{\"a\":2}")

        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = OfflineCache(directory: dir)
        try cache.saveSnapshot("{}", version: "\"v1\"")
        XCTAssertEqual(cache.snapshotVersion, "\"v1\"")
        try cache.saveSnapshot("{}", version: nil)
        XCTAssertNil(cache.snapshotVersion, "a snapshot given no version keeps none")
    }

    func testAnotherAuthorizationIsAnotherAnswer() {
        let url = URL(string: "http://example/api/ui")!
        XCTAssertNotEqual(RevalidatingExchange.key(url, "Bearer a"), RevalidatingExchange.key(url, "Bearer b"))
        XCTAssertEqual(RevalidatingExchange.key(url, nil), RevalidatingExchange.key(url, nil))
    }

    func testConcurrentAnswersNeverPairOneETagWithAnothersBody() async throws {
        final class AlternatingServer: HTTPExchange, @unchecked Sendable {
            let versions: [(etag: String, body: Data)] = [
                ("\"v-alpha\"", Data(repeating: UInt8(ascii: "A"), count: 4096)),
                ("\"v-beta\"", Data(repeating: UInt8(ascii: "B"), count: 8192)),
            ]
            let counter = OSAllocatedUnfairLock(initialState: 0)
            let revalidate = OSAllocatedUnfairLock(initialState: false)
            let seenIfNoneMatch = OSAllocatedUnfairLock<String?>(initialState: nil)

            func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
                let a = try await respond(request)
                return (a.status, a.body)
            }

            func respond(_ request: URLRequest) async throws -> HTTPAnswer {
                if revalidate.withLock({ $0 }), let held = request.value(forHTTPHeaderField: "If-None-Match") {
                    seenIfNoneMatch.withLock { $0 = held }
                    return HTTPAnswer(status: 304, headers: ["etag": held], body: Data())
                }
                let index = counter.withLock { n -> Int in
                    defer { n += 1 }
                    return n % 2
                }
                try? await Task.sleep(nanoseconds: UInt64((index + 1) * 50_000))
                let v = versions[index]
                return HTTPAnswer(status: 200, headers: ["etag": v.etag], body: v.body)
            }
        }

        let server = AlternatingServer()
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exchange = RevalidatingExchange(inner: server, directory: dir)
        let request = URLRequest(url: URL(string: "http://iroh/api/ui/page?format=panes")!)

        for _ in 0..<8 {
            server.revalidate.withLock { $0 = false }
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<16 {
                    group.addTask { _ = try await exchange.respond(request) }
                }
                try await group.waitForAll()
            }
            server.revalidate.withLock { $0 = true }
            let revalidated = try await exchange.respond(request)
            let held = server.seenIfNoneMatch.withLock { $0 }
            let expected = server.versions.first { $0.etag == held }?.body
            XCTAssertNotNil(expected, "a 304 must ask with one of the stored ETags (\(String(describing: held)))")
            XCTAssertEqual(revalidated.body, expected, "stored body must match the stored ETag")
        }
    }

    func testPruneRemovesLegacySplitFiles() throws {
        let server = Server()
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exchange = RevalidatingExchange(inner: server, directory: dir)
        try Data("\"old\"".utf8).write(to: dir.appendingPathComponent("deadbeef.etag"))
        try Data("old".utf8).write(to: dir.appendingPathComponent("deadbeef.body"))
        exchange.prune()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }
}

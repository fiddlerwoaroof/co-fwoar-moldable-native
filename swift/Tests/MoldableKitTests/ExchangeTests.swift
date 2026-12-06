import XCTest

@testable import MoldableCore

/// An exchange that answers from a function and keeps what it was sent.
final class RecordingExchange: HTTPExchange, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [URLRequest] = []
    let answer: @Sendable (URLRequest) -> (Int, Data)
    init(_ answer: @escaping @Sendable (URLRequest) -> (Int, Data)) { self.answer = answer }
    var requests: [URLRequest] { lock.withLock { sent } }
    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        lock.withLock { sent.append(request) }
        // through the bytes, as a stream carrier would send them
        let wire = HTTP1.encode(request)
        XCTAssertFalse(wire.isEmpty)
        let (status, body) = answer(request)
        return (status, body)
    }
}

final class ExchangeTests: XCTestCase {
    func testARequestIsWrittenAsHTTP1() throws {
        var request = URLRequest(url: URL(string: "http://iroh/api/ui/page?format=panes&state=%7B%7D")!)
        request.httpMethod = "POST"
        request.httpBody = Data("{\"a\":1}".utf8)
        request.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        request.setValue("evil\r\nX-Injected: 1", forHTTPHeaderField: "X-Note")
        let text = String(decoding: HTTP1.encode(request), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("POST /api/ui/page?format=panes&state=%7B%7D HTTP/1.1\r\n"), text)
        XCTAssertTrue(text.contains("Authorization: Bearer t\r\n"))
        XCTAssertTrue(text.contains("Host: iroh\r\n"))
        XCTAssertFalse(text.contains("\r\nX-Injected"), "a header cannot end itself early")
        XCTAssertTrue(text.hasSuffix("Content-Length: 7\r\nConnection: close\r\n\r\n{\"a\":1}"))
    }

    func testAResponseIsRead() throws {
        let wire = Data("HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}trailing".utf8)
        let (status, headers, body) = try HTTP1.decode(wire)
        XCTAssertEqual(status, 403)
        XCTAssertEqual(headers["content-type"], "application/json")
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "{}")
        XCTAssertThrowsError(try HTTP1.decode(Data("nonsense".utf8)))
        XCTAssertThrowsError(try HTTP1.decode(Data("SPDY 200\r\n\r\n".utf8)))
        XCTAssertThrowsError(
            try HTTP1.decode(Data("HTTP/1.1 200 OK\r\nETag: \"v1\"\r\nContent-Length: 10\r\n\r\nshort".utf8)),
            "a body shorter than Content-Length is refused so RevalidatingExchange never caches a truncated answer")
        XCTAssertThrowsError(
            try HTTP1.decode(Data("HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n".utf8)))
        XCTAssertThrowsError(
            try HTTP1.decode(Data("HTTP/1.1 200 OK\r\nContent-Length: abc\r\n\r\n".utf8)))
    }

    func testATransportGoesThroughItsExchange() async throws {
        let exchange = RecordingExchange { request in
            if request.url?.path == "/api/pair" { return (200, Data("{\"name\":\"phone\"}".utf8)) }
            return (200, Data("{\"uis\":[{\"name\":\"a\",\"title\":\"A\"}],\"library\":{}}".utf8))
        }
        let transport = HTTPTransport(base: URL(string: "http://iroh")!, token: "own", exchange: exchange)
        let uis = try await transport.listing()
        XCTAssertEqual(uis.map(\.name), ["a"])
        let paired = try await transport.post("/api/pair", ["name": "phone"], token: "pairing")
        XCTAssertEqual(paired["name"]?.string, "phone")
        let sent = exchange.requests
        XCTAssertEqual(sent.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer own", "Bearer pairing"])
        XCTAssertEqual(sent.map(\.httpMethod), ["GET", "POST"])
        XCTAssertEqual(sent[1].httpBody.map { String(decoding: $0, as: UTF8.self) }, "{\"name\":\"phone\"}")
    }

    func testARefusalSaysWhy() async throws {
        let transport = HTTPTransport(
            base: URL(string: "http://iroh")!,
            exchange: RecordingExchange { _ in
                (403, Data("{\"error\":\"this device is not paired with this server\"}".utf8))
            })
        do {
            _ = try await transport.listing()
            XCTFail("a refusal is an error")
        } catch let refused as HTTPTransport.Refused {
            XCTAssertEqual(refused.status, 403)
            XCTAssertEqual(refused.message, "this device is not paired with this server")
        }
    }
}

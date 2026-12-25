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

/// A response handed over a piece at a time, as a carrier's stream hands it over; it
/// counts the pieces asked for, and may hold the rest back until told to go on.
actor Pieces {
    private var pieces: [Data]
    private(set) var asked = 0
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private let holdAfter: Int?
    init(_ texts: [String], holdAfter: Int? = nil) {
        pieces = texts.map { Data($0.utf8) }
        self.holdAfter = holdAfter
    }
    init(bytes: [Data]) {
        pieces = bytes
        holdAfter = nil
    }
    func next() async -> Data {
        if let holdAfter, asked == holdAfter, !released { await withCheckedContinuation { gate = $0 } }
        asked += 1
        return pieces.isEmpty ? Data() : pieces.removeFirst()
    }
    func release() {
        released = true
        gate?.resume()
        gate = nil
    }
}

final class ExchangeTests: XCTestCase {
    func testAStreamOfEventsIsReadAsItArrives() async throws {
        // cut in the middle of the head, of a line and of a character (é is two bytes)
        let event = Array("data: caf\u{e9}\n\n".utf8)
        let pieces = Pieces(bytes: [
            Data("HTTP/1.1 200 OK\r\nContent-Type: text/eve".utf8),
            Data("nt-stream\r\nConnection: close\r\n\r\ndata: one\n\ndata: tw".utf8),
            Data("o\r\n\n".utf8) + Data(event[..<10]),
            Data(event[10...]) + Data("data: last".utf8),
        ])
        let answer = try await HTTP1.lines(reading: { await pieces.next() })
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.headers["content-type"], "text/event-stream")
        var lines: [String] = []
        for try await line in answer.lines { lines.append(line) }
        XCTAssertEqual(lines, ["data: one", "", "data: two", "", "data: caf\u{e9}", "", "data: last"])
    }

    func testAnEventIsHandedOverBeforeTheNextArrives() async throws {
        // the server has sent the head and one event, and is still making the next
        let pieces = Pieces(["HTTP/1.1 200 OK\r\n\r\ndata: first\n\n", "data: second\n\n"], holdAfter: 1)
        let answer = try await HTTP1.lines(reading: { await pieces.next() })
        var iterator = answer.lines.makeAsyncIterator()
        let first = try await iterator.next()
        XCTAssertEqual(first, "data: first", "without waiting for what is still to come")
        await pieces.release()
        var rest: [String] = []
        while let line = try await iterator.next() { rest.append(line) }
        XCTAssertEqual(rest, ["", "data: second", ""])
    }

    func testAnAnswerThatIsNoStreamIsReadWhole() async throws {
        // a refusal: its length said, and nothing handed over until all of it is there
        let pieces = Pieces(["HTTP/1.1 400 Bad Request\r\nContent-Length: 26\r\n\r\n{\"error\":\"empty", " question\"}"])
        let answer = try await HTTP1.lines(reading: { await pieces.next() })
        XCTAssertEqual(answer.status, 400)
        var lines: [String] = []
        for try await line in answer.lines { lines.append(line) }
        XCTAssertEqual(lines, ["{\"error\":\"empty question\"}"])
        let none = Pieces(["HTTP/1.1 200 OK\r\nno end"])
        do {
            _ = try await HTTP1.lines(reading: { await none.next() })
            XCTFail("a head that never ends is no response")
        } catch is HTTP1.Malformed {}
    }

    /// What a web view is given (ticket e9fbf158): the head as soon as it has come, and
    /// the body's pieces as they come, the second held back while the first is read.
    func testAnAnswerArrivesPieceByPiece() async throws {
        let pieces = Pieces(
            ["HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\ndata: first\n\n", "data: second\n\n"], holdAfter: 1)
        let answer = try await HTTP1.arriving(reading: { await pieces.next() })
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.headers["content-type"], "text/event-stream")
        XCTAssertNil(answer.length, "a stream says no length")
        var iterator = answer.body.makeAsyncIterator()
        let first = try await iterator.next()
        XCTAssertEqual(first, Data("data: first\n\n".utf8), "without waiting for what is still to come")
        await pieces.release()
        var rest = Data()
        while let piece = try await iterator.next() { rest.append(piece) }
        XCTAssertEqual(rest, Data("data: second\n\n".utf8))
    }

    func testAnAnswerOfASaidLengthEndsThereAndATruncatedOneFails() async throws {
        let pieces = Pieces(["HTTP/1.1 200 OK\r\nContent-Length: 11\r\n\r\nhello", " world and what follows"])
        let whole = try await HTTP1.arriving(reading: { await pieces.next() }).whole()
        XCTAssertEqual(String(decoding: whole.body, as: UTF8.self), "hello world")
        let short = Pieces(["HTTP/1.1 200 OK\r\nContent-Length: 11\r\n\r\nhello"])
        do {
            _ = try await HTTP1.arriving(reading: { await short.next() }).whole()
            XCTFail("a body shorter than it says is refused")
        } catch is HTTP1.Malformed {}
    }

    func testACompressedAnswerArrivesWholeAndInflated() async throws {
        // "hello\n", gzipped
        let gzipped = Data(base64Encoded: "H4sIAAAAAAAAA8tIzcnJ5wIAIDA6NgYAAAA=")!
        let head = Data("HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: \(gzipped.count)\r\n\r\n".utf8)
        let pieces = Pieces(bytes: [head + gzipped.prefix(5), gzipped.dropFirst(5)])
        let answer = try await HTTP1.arriving(reading: { await pieces.next() })
        XCTAssertEqual(answer.length, 6)
        let body = try await answer.whole().body
        XCTAssertEqual(body, Data("hello\n".utf8))
    }

    /// Whoever reads the body letting it go before its end is told to the carrier, which
    /// stops the stream (over Iroh: `recv.stop`).
    func testAnAnswerLetGoOfBeforeItsEndIsStopped() async throws {
        let pieces = Pieces(["HTTP/1.1 200 OK\r\n\r\ndata: first\n\n", "data: second\n\n"], holdAfter: 1)
        let stopped = expectation(description: "stopped")
        let answer = try await HTTP1.arriving(reading: { await pieces.next() }, stopped: { stopped.fulfill() })
        let reader = Task {
            for try await _ in answer.body {}
        }
        try await Task.sleep(for: .milliseconds(50))
        reader.cancel()
        await fulfillment(of: [stopped], timeout: 5)
        await pieces.release()
    }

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

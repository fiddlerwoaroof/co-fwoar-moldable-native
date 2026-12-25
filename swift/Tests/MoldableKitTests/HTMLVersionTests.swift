import WebKit
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

#if os(macOS)
import AppKit
#endif

/// An exchange that answers as a server does, each answer saying what it is.
final class TypedExchange: HTTPExchange, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [URLRequest] = []
    let answer: @Sendable (URLRequest) -> (Int, String, Data)
    init(_ answer: @escaping @Sendable (URLRequest) -> (Int, String, Data)) { self.answer = answer }
    var requests: [URLRequest] { lock.withLock { sent } }
    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let said = try await respond(request)
        return (said.status, said.body)
    }
    func respond(_ request: URLRequest) async throws -> HTTPAnswer {
        lock.withLock { sent.append(request) }
        let (status, type, body) = answer(request)
        return HTTPAnswer(status: status, headers: ["content-type": type], body: body)
    }
}

/// A transport whose one answer arrives as the test says: its head, then each piece the
/// test hands over, and it sees whether its body was let go of before its end.
final class ArrivingTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var body: AsyncThrowingStream<Data, Error>.Continuation?
    private var ended: AsyncThrowingStream<Data, Error>.Continuation.Termination?
    private var asked: [ServerRequest] = []

    func listing() async throws -> [UIEntry] { [] }
    func panes(name: String, state: JSON) async throws -> PaneTree { throw NotWritable() }
    func snapshot() async throws -> String { "" }
    func library() async throws -> [String: String] { [:] }

    var requests: [ServerRequest] { lock.withLock { asked } }
    /// How its body ended, if it has: `.cancelled` where the reader let it go.
    var termination: AsyncThrowingStream<Data, Error>.Continuation.Termination? { lock.withLock { ended } }
    var stopped: Bool {
        if case .cancelled = termination { return true }
        return false
    }

    func arriving(_ asked: ServerRequest) async throws -> HTTPArriving {
        let (stream, c) = AsyncThrowingStream<Data, Error>.makeStream()
        c.onTermination = { [weak self] how in self?.lock.withLock { self?.ended = how } }
        lock.withLock {
            self.asked.append(asked)
            body = c
        }
        c.yield(Data("data: {\"type\":\"open\",\"stream\":\"s1\"}\n\n".utf8))
        return HTTPArriving(status: 200, headers: ["content-type": "text/event-stream", "content-length": "9999"], body: stream)
    }

    func hand(_ text: String) { _ = lock.withLock { body }?.yield(Data(text.utf8)) }
    func finish() { lock.withLock { body }?.finish() }
}

/// A web view's request, as WebKit hands one to a scheme handler: what it is told is kept.
@MainActor
final class SchemeTask: NSObject, @preconcurrency WKURLSchemeTask {
    let request: URLRequest
    var response: URLResponse?
    var pieces: [Data] = []
    var finished = false
    var failed: Error?
    /// Whether it was told anything after it was stopped: WebKit raises for that.
    var toldAfterStop = false
    var stopped = false

    init(_ url: String) { request = URLRequest(url: URL(string: url)!) }

    private func told() { if stopped { toldAfterStop = true } }
    func didReceive(_ response: URLResponse) {
        told()
        self.response = response
    }
    func didReceive(_ data: Data) {
        told()
        pieces.append(data)
    }
    func didFinish() {
        told()
        finished = true
    }
    func didFailWithError(_ error: any Error) {
        told()
        failed = error
    }
}

/// The server's HTML in a web view: every request of the page's is the transport's.
final class HTMLVersionTests: XCTestCase {
    func testAnAddressOfTheServersIsOneOfTheWebViewsOwnScheme() throws {
        let url = try XCTUnwrap(ServerPages.url(for: "/ui/tickets?ticket=ticket%3A12f99dd3#notes"))
        XCTAssertEqual(url.scheme, ServerPages.scheme)
        XCTAssertEqual(url.absoluteString, "moldable-server://server/ui/tickets?ticket=ticket%3A12f99dd3#notes")
        XCTAssertEqual(ServerPages.url(for: "log")?.path, "/log")
    }

    func testAWebViewsRequestIsAskedOfTheTransportAsWritten() throws {
        var asked = URLRequest(url: URL(string: "moldable-server://server/api/reply?x=a%20b")!)
        asked.httpMethod = "POST"
        asked.httpBody = Data("{\"text\":\"so\"}".utf8)
        asked.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let request = try XCTUnwrap(ServerPages.request(asked))
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/api/reply")
        XCTAssertEqual(request.query, "x=a%20b", "the query stays as the page wrote it")
        XCTAssertEqual(request.headers["Content-Type"], "application/json")
        XCTAssertEqual(request.body, Data("{\"text\":\"so\"}".utf8))
        XCTAssertNil(ServerPages.request(URLRequest(url: URL(string: "https://example.com/")!)), "not one of the server's")
        XCTAssertEqual(ServerPages.request(URLRequest(url: URL(string: "moldable-server://server")!))?.path, "/")
    }

    /// A web view hands a file's body over as a stream that may say it has nothing
    /// available before it is first read (ticket 256e29fc): read to its end all the same,
    /// or the upload arrives empty.
    func testABodyStreamIsReadToItsEndThoughNothingIsAvailableAtFirst() throws {
        final class Late: InputStream {
            let bytes: [UInt8]
            var at = 0
            var opened = false
            init(_ data: Data) { bytes = [UInt8](data); super.init(data: Data()) }
            override func open() { opened = true }
            override func close() {}
            // (nothing until the first read, as a body still on its way says)
            override var hasBytesAvailable: Bool { opened && at > 0 && at < bytes.count }
            override var streamStatus: Stream.Status { at >= bytes.count ? .atEnd : .open }
            override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
                let n = min(len, 1000, bytes.count - at)
                for i in 0..<n { buffer[i] = bytes[at + i] }
                at += n
                return n
            }
        }
        let file = Data((0..<5000).map { UInt8($0 % 251) })
        var asked = URLRequest(url: URL(string: "moldable-server://server/api/ingest-file?batch=ab12cd34&file=IMG.JPG")!)
        asked.httpMethod = "POST"
        asked.httpBodyStream = Late(file)
        XCTAssertEqual(try XCTUnwrap(ServerPages.request(asked)).body, file)
    }

    func testTheTransportPresentsItsOwnTokenAndNeverThePages() async throws {
        let exchange = RecordingExchange { _ in (404, Data("no such page".utf8)) }
        let transport = HTTPTransport(base: URL(string: "http://iroh/wiki/")!, token: "mine", exchange: exchange)
        let answer = try await transport.answer(
            ServerRequest(
                method: "GET", path: "/ui/tickets", query: "ticket=ticket%3Aab",
                headers: ["Authorization": "Bearer theirs", "Accept": "text/html", "Cookie": "a=b", "Host": "server"]))
        XCTAssertEqual(answer.status, 404, "an answer is handed over whatever its status")
        XCTAssertEqual(String(decoding: answer.body, as: UTF8.self), "no such page")
        let sent = try XCTUnwrap(exchange.requests.first)
        XCTAssertEqual(sent.url?.absoluteString, "http://iroh/wiki/ui/tickets?ticket=ticket%3Aab", "under the server's base")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer mine")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Accept"), "text/html")
        XCTAssertNil(sent.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(sent.value(forHTTPHeaderField: "Host"))
    }

    func testAnAnswerReachesTheWebViewWithoutWhatDescribedTheWire() throws {
        let url = URL(string: "moldable-server://server/log")!
        let answer = HTTPAnswer(
            status: 200,
            headers: ["content-type": "text/html; charset=utf-8", "content-encoding": "gzip", "content-length": "12", "etag": "\"v\""],
            body: Data("<p>hello!</p>".utf8))
        let response = try XCTUnwrap(ServerPages.response(to: url, answer))
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "text/html; charset=utf-8")
        XCTAssertNil(response.value(forHTTPHeaderField: "Content-Encoding"), "the body arrives inflated")
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Length"), "13")
        XCTAssertEqual(response.value(forHTTPHeaderField: "Etag"), "\"v\"")
    }

    /// In a web view itself: the page, the script it names and what the script posts are
    /// each asked of the transport, and nothing of the network.
    @MainActor
    func testAPageItsScriptAndWhatTheScriptPostsAllTravelByTheTransport() async throws {
        let exchange = TypedExchange { request in
            switch request.url?.path {
            case "/log":
                return (200, "text/html; charset=utf-8", Data("<!doctype html><title>first</title><script src=\"/app.js\"></script>".utf8))
            case "/app.js":
                return (
                    200, "text/javascript",
                    Data(
                        """
                        fetch("/api/reply?n=1", {
                          method: "POST", headers: {"Content-Type": "application/json"}, body: JSON.stringify({text: "so"})
                        }).then((r) => r.text())
                          .then((t) => { document.title = "answered " + t; })
                          .catch((e) => { document.title = "threw " + e; });
                        """.utf8)
                )
            case "/api/reply":
                return (200, "text/plain", Data("ok".utf8))
            default:
                return (404, "text/plain", Data())
            }
        }
        let page = ServerPage(transport: HTTPTransport(base: URL(string: "http://iroh")!, token: "mine", exchange: exchange))
        page.open("/log")
        for _ in 0..<200 where page.web.title != "answered ok" { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(page.web.title, "answered ok", "\(exchange.requests.map { $0.url?.absoluteString ?? "" })")
        let sent = exchange.requests
        XCTAssertEqual(sent.map { $0.url?.path }, ["/log", "/app.js", "/api/reply"])
        let post = try XCTUnwrap(sent.last)
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertEqual(post.url?.query, "n=1")
        XCTAssertEqual(post.httpBody, Data("{\"text\":\"so\"}".utf8), "a script's body arrives")
        XCTAssertTrue(sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer mine" })
    }

    /// A live server's own page, where one is named (MOLDABLE_SERVER, and
    /// MOLDABLE_HTML_PAGE for an address other than "/"): it draws, and its scripts run
    /// and ask the server what they need, under the web view's scheme.
    @MainActor
    func testALiveServersPageDrawsAndItsScriptsRun() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["MOLDABLE_SERVER"], let base = URL(string: server) else {
            throw XCTSkip("MOLDABLE_SERVER names no server")
        }
        let page = ServerPage(transport: HTTPTransport(base: base, token: env["MOLDABLE_TOKEN"]))
        #if os(macOS)
        // on screen, as it is in the app: WebKit holds back a view that no window shows
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.web
        window.orderFront(nil)
        defer { window.close() }
        #endif
        let began = Date()
        page.open(env["MOLDABLE_HTML_PAGE"] ?? "/")
        let drawn = "document.querySelectorAll('main a[href], #article a[href], .ui-node').length"
        var links = 0
        for _ in 0..<200 where links == 0 {
            try await Task.sleep(for: .milliseconds(100))
            links = (try? await page.web.evaluateJavaScript(drawn) as? Int) ?? 0
        }
        XCTAssertGreaterThan(links, 0, "the page is drawn")
        XCTAssertNil(page.failed)
        let ran = try await page.web.evaluateJavaScript("typeof window.moldable") as? String
        XCTAssertEqual(ran, "object", "its script ran")
        let scheme = try await page.web.evaluateJavaScript("location.protocol") as? String
        XCTAssertEqual(scheme, ServerPages.scheme + ":")
        XCTAssertLessThan(Date().timeIntervalSince(began), 30, "and is at rest soon after")
    }

    /// A stream of events reaches the web view as it goes (ticket e9fbf158): the head and
    /// the first event while the second is still to come — `/api/follow`'s "open" event,
    /// which the page waits on before it subscribes to anything.
    @MainActor
    func testAnAnswerReachesTheWebViewAsItArrives() async throws {
        let transport = ArrivingTransport()
        let handler = ServerSchemeHandler(transport: transport)
        let task = SchemeTask("moldable-server://server/api/follow")
        handler.webView(WKWebView(), start: task)
        for _ in 0..<200 where task.pieces.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let response = try XCTUnwrap(task.response as? HTTPURLResponse)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Type"), "text/event-stream")
        XCTAssertNil(response.value(forHTTPHeaderField: "Content-Length"), "not known of a body still arriving")
        XCTAssertEqual(task.pieces, [Data("data: {\"type\":\"open\",\"stream\":\"s1\"}\n\n".utf8)])
        XCTAssertFalse(task.finished, "the first event is handed over before the second is sent")
        transport.hand("data: {\"rows\":[]}\n\n")
        transport.finish()
        for _ in 0..<200 where !task.finished { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(task.pieces.count, 2)
        XCTAssertTrue(task.finished)
        XCTAssertNil(task.failed)
        XCTAssertFalse(transport.stopped, "read to its end")
    }

    /// A request the web view stops (a sheet closed on a followed view) stops its answer —
    /// the transport sees its body let go of, and over Iroh the stream is stopped — and the
    /// web view's task is told nothing more.
    @MainActor
    func testARequestTheWebViewStopsStopsItsAnswer() async throws {
        let transport = ArrivingTransport()
        let handler = ServerSchemeHandler(transport: transport)
        let task = SchemeTask("moldable-server://server/api/follow")
        handler.webView(WKWebView(), start: task)
        for _ in 0..<200 where task.pieces.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(task.pieces.count, 1)
        task.stopped = true
        handler.webView(WKWebView(), stop: task)
        for _ in 0..<200 where !transport.stopped { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(transport.stopped, "the answer is let go of: \(String(describing: transport.termination))")
        transport.hand("data: late\n\n")
        transport.finish()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(task.toldAfterStop, "nothing is said to a task once it has stopped")
        XCTAssertFalse(task.finished)
        XCTAssertNil(task.failed)
    }

    /// A carrier that has an answer only whole (the default) hands it over in one piece,
    /// its length said.
    func testAWholeAnswerArrivesInOnePieceItsLengthSaid() async throws {
        let transport = HTTPTransport(
            base: URL(string: "http://iroh")!,
            exchange: TypedExchange { _ in (200, "text/html", Data("<p>hello!</p>".utf8)) })
        let answer = try await transport.arriving(ServerRequest(path: "/log"))
        XCTAssertEqual(answer.length, 13)
        let response = try XCTUnwrap(ServerPages.response(to: URL(string: "moldable-server://server/log")!, answer))
        XCTAssertEqual(response.value(forHTTPHeaderField: "Content-Length"), "13")
        let body = try await answer.whole().body
        XCTAssertEqual(body, Data("<p>hello!</p>".utf8))
    }

    func testATransportWithNoServerRefuses() async throws {
        struct Nowhere: Transport {
            func listing() async throws -> [UIEntry] { [] }
            func panes(name: String, state: JSON) async throws -> PaneTree { throw NotWritable() }
            func snapshot() async throws -> String { "" }
            func library() async throws -> [String: String] { [:] }
        }
        do {
            _ = try await Nowhere().answer(ServerRequest(path: "/"))
            XCTFail("answered")
        } catch is NotWritable {}
    }
}

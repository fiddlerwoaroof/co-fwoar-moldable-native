import XCTest

@testable import MoldableCore

/// Request timings: the server's account read from its Server-Timing header, the line
/// logged, and the log keeping only the latest.
final class RequestLogTests: XCTestCase {
    func testServerTimingIsReadByName() {
        XCTAssertEqual(RequestLog.serverTiming("draw;dur=6.5, encode;dur=0.7"), ["draw": 6.5, "encode": 0.7])
        XCTAssertEqual(RequestLog.serverTiming("cache;desc=\"hit\", db;dur=53"), ["db": 53])
        XCTAssertEqual(RequestLog.serverTiming(nil), [:])
        XCTAssertEqual(RequestLog.serverTiming(""), [:])
    }

    func testTheLineSaysWhatTheWaitWasSpentOn() {
        let timing = RequestTiming(
            method: "GET", path: "/api/ui/page", status: 200, bytes: 5090, total: 182.25, connecting: 120,
            server: ["draw": 6.5, "encode": 0.7], route: "relay", rtt: 48)
        XCTAssertEqual(
            timing.line,
            "GET /api/ui/page 200 5090B 182.2ms · connecting 120.0ms · server draw 6.5ms · server encode 0.7ms · relay · rtt 48.0ms")
    }

    func testALineNamesTheStateItAskedFor() {
        let asked = URLRequest(url: URL(string: "http://iroh/api/ui/page?format=panes&state=%7B%22page%22%3A%22iroh%22%7D")!)
        XCTAssertEqual(RequestLog.detail(of: asked), "{\"page\":\"iroh\"}")
        XCTAssertNil(RequestLog.detail(of: URLRequest(url: URL(string: "http://iroh/api/ui/shell?format=panes&state=%7B%7D")!)))
        XCTAssertNil(RequestLog.detail(of: URLRequest(url: URL(string: "http://iroh/api/ui")!)))
        let timing = RequestTiming(
            method: "GET", path: "/api/ui/page", status: 200, bytes: 1, total: 2, window: 12000, detail: "{\"page\":\"iroh\"}")
        XCTAssertEqual(timing.line, "GET /api/ui/page {\"page\":\"iroh\"} 200 1B 2.0ms · window 12000B")
    }

    func testTheLogKeepsTheLatest() {
        for i in 0..<(RequestLog.capacity + 5) {
            RequestLog.record(RequestTiming(method: "GET", path: "/\(i)", status: 200, bytes: 0, total: 1))
        }
        let recent = RequestLog.recent
        XCTAssertEqual(recent.count, RequestLog.capacity)
        XCTAssertEqual(recent.last?.path, "/\(RequestLog.capacity + 4)")
    }
}

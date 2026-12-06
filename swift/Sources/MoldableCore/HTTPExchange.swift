import Foundation

/// How a request reaches a server and its answer comes back: `URLSession` over the
/// network (the default), or another carrier (MoldableIroh's, over an Iroh stream).
/// The ports never know which: they talk to a `Transport`.
/// An answer: its status, its headers (their names lower-cased) and its body.
public struct HTTPAnswer: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

public protocol HTTPExchange: Sendable {
    /// Send one request -> (status, body).
    func send(_ request: URLRequest) async throws -> (status: Int, body: Data)
    /// Send one request -> its answer, headers and all (what a cache keeps a version by).
    func respond(_ request: URLRequest) async throws -> HTTPAnswer
    /// Send one request -> (status, its body's lines as they arrive): a stream of events.
    func lines(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>)
    /// Ready whatever a first request would wait on (a connection to make), so it does not.
    func warm() async
    /// Let go of any connection, endpoint or port mapping held by the carrier.
    func close() async
}

extension HTTPExchange {
    /// A carrier that hands over no headers answers with none.
    public func respond(_ request: URLRequest) async throws -> HTTPAnswer {
        let (status, body) = try await send(request)
        return HTTPAnswer(status: status, body: body)
    }

    /// A carrier with nothing to ready (the network's own: URLSession) does nothing.
    public func warm() async {}

    /// A carrier with nothing of its own to close does nothing.
    public func close() async {}

    /// A carrier that cannot hand over a body as it arrives hands it over whole: its
    /// lines all at once, at the end.
    public func lines(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>) {
        let (status, body) = try await send(request)
        let lines = String(decoding: body, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        return (
            status,
            AsyncThrowingStream { c in
                for line in lines { c.yield(String(line)) }
                c.finish()
            }
        )
    }
}

/// The network, by URLSession.
public struct URLSessionExchange: HTTPExchange {
    public init() {}
    public func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let answer = try await respond(request)
        return (answer.status, answer.body)
    }

    public func respond(_ request: URLRequest) async throws -> HTTPAnswer {
        let start = ContinuousClock.now
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        var headers: [String: String] = [:]
        for (name, value) in http?.allHeaderFields ?? [:] {
            if let name = name as? String { headers[name.lowercased()] = "\(value)" }
        }
        RequestLog.record(
            RequestTiming(
                method: request.httpMethod ?? "GET", path: request.url?.path ?? "", status: status, bytes: data.count,
                total: RequestLog.since(start),
                server: RequestLog.serverTiming(http?.value(forHTTPHeaderField: "Server-Timing")),
                detail: RequestLog.detail(of: request)))
        return HTTPAnswer(status: status, headers: headers, body: data)
    }

    public func lines(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>) {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (
            status,
            AsyncThrowingStream { c in
                let task = Task {
                    do {
                        for try await line in bytes.lines { c.yield(line) }
                        c.finish()
                    } catch {
                        c.finish(throwing: error)
                    }
                }
                c.onTermination = { _ in task.cancel() }
            }
        )
    }
}

/// HTTP/1.1 as bytes, for a carrier that has a stream and no HTTP of its own: one
/// request per stream, its length given, the connection closed after the answer —
/// what `co.fwoar.moldable-native.iroh` reads and writes on the server.
public enum HTTP1 {
    public struct Malformed: Error, CustomStringConvertible {
        public var description: String
        public init(description: String) { self.description = description }
    }

    /// A request's bytes: its path and query only (the host is the carrier's), its
    /// headers, a Content-Length, `Connection: close`.
    public static func encode(_ request: URLRequest) -> Data {
        let url = request.url
        var target = url.map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? $0.path } ?? "/"
        if target.isEmpty { target = "/" }
        if let query = url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedQuery }) {
            target += "?" + query
        }
        let body = request.httpBody ?? Data()
        var head = "\(request.httpMethod ?? "GET") \(target) HTTP/1.1\r\n"
        var fields = request.allHTTPHeaderFields ?? [:]
        fields.removeValue(forKey: "Content-Length")
        fields.removeValue(forKey: "Connection")
        if fields.keys.first(where: { $0.lowercased() == "host" }) == nil { fields["Host"] = url?.host ?? "moldable" }
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            // a header is one line: what would end it early is dropped
            let clean = value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            head += "\(name): \(clean)\r\n"
        }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    /// A response's status, headers (names in lower case) and body.
    public static func decode(_ data: Data) throws -> (status: Int, headers: [String: String], body: Data) {
        let separator = Data("\r\n\r\n".utf8)
        guard let end = data.range(of: separator) else { throw Malformed(description: "no end to the response's head") }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst().split(separator: " ", maxSplits: 2)
        guard statusLine.count >= 2, statusLine[0].hasPrefix("HTTP/1."), let status = Int(statusLine[1]) else {
            throw Malformed(description: "not an HTTP/1.1 status line")
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var body = data[end.upperBound...]
        if let rawLength = headers["content-length"] {
            guard let length = Int(rawLength), length >= 0 else {
                throw Malformed(description: "invalid Content-Length (\(rawLength))")
            }
            guard body.count >= length else {
                throw Malformed(description: "truncated HTTP/1.1 body (\(body.count) of \(length) bytes)")
            }
            body = body.prefix(length)
        }
        if headers["content-encoding"]?.lowercased() == "gzip" {
            return (status, headers, try Gzip.decompress(Data(body)))
        }
        return (status, headers, Data(body))
    }
}

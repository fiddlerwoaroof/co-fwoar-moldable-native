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

    /// What ends a response's head.
    static let headEnd = Data("\r\n\r\n".utf8)

    /// A response's status, headers (names in lower case) and body.
    public static func decode(_ data: Data) throws -> (status: Int, headers: [String: String], body: Data) {
        let (status, headers, end) = try head(data)
        var body = data[end...]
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

    /// A response's head: its status, its headers (names in lower case) and where its
    /// body begins.
    static func head(_ data: Data) throws -> (status: Int, headers: [String: String], body: Data.Index) {
        guard let end = data.range(of: headEnd) else { throw Malformed(description: "no end to the response's head") }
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
        return (status, headers, end.upperBound)
    }

    /// A response read as it arrives -> its status, its headers, and its body's lines
    /// as they come: a stream of events, each handed over when its line is whole.
    /// `read` gives the next bytes of the response, however they happen to be cut (in
    /// the middle of the head, of a line, of a character), and none at its end.
    /// `stopped` is told when whoever reads the lines stops before the end. A response
    /// that says how long it is (or is compressed) is no stream: it is read to its end
    /// and its lines handed over together, as `decode` reads it.
    public static func lines(
        headLimit: Int = 64 * 1024,
        reading read: @escaping @Sendable () async throws -> Data,
        stopped: (@Sendable () -> Void)? = nil
    ) async throws -> (status: Int, headers: [String: String], lines: AsyncThrowingStream<String, Error>) {
        var buffer = Data()
        while buffer.range(of: headEnd) == nil {
            guard buffer.count <= headLimit else { throw Malformed(description: "no end to the response's head") }
            let more = try await read()
            if more.isEmpty { break }
            buffer.append(more)
        }
        let (status, headers, bodyStart) = try head(buffer)
        if headers["content-length"] != nil || headers["content-encoding"] != nil {
            return (status, headers, try await wholeLines(buffer, reading: read))
        }
        return (status, headers, arrivingLines(Data(buffer[bodyStart...]), reading: read, stopped: stopped))
    }

    /// The lines of a response that is no stream: the rest of it read, its body's lines
    /// handed over together.
    private static func wholeLines(
        _ begun: Data, reading read: @escaping @Sendable () async throws -> Data
    ) async throws -> AsyncThrowingStream<String, Error> {
        var buffer = begun
        while true {
            let more = try await read()
            if more.isEmpty { break }
            buffer.append(more)
        }
        let lines = String(decoding: try decode(buffer).body, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
        return AsyncThrowingStream { c in
            for line in lines { c.yield(String(line)) }
            c.finish()
        }
    }

    /// The lines of a body as it arrives, `first` being what of it came with the head.
    private static func arrivingLines(
        _ first: Data, reading read: @escaping @Sendable () async throws -> Data, stopped: (@Sendable () -> Void)?
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { c in
            let task = Task {
                var pending = first
                // every whole line held, handed over; at the end, what is left too
                func hand(last: Bool) {
                    while let newline = pending.firstIndex(of: 0x0A) {
                        var line = pending[pending.startIndex..<newline]
                        if line.last == 0x0D { line = line.dropLast() }
                        c.yield(String(decoding: line, as: UTF8.self))
                        pending = Data(pending[pending.index(after: newline)...])
                    }
                    if last, !pending.isEmpty { c.yield(String(decoding: pending, as: UTF8.self)) }
                }
                do {
                    hand(last: false)
                    while true {
                        try Task.checkCancellation()
                        let more = try await read()
                        if more.isEmpty { break }
                        pending.append(more)
                        hand(last: false)
                    }
                    hand(last: true)
                    c.finish()
                } catch {
                    c.finish(throwing: error)
                }
            }
            c.onTermination = { reason in
                task.cancel()
                if case .cancelled = reason { stopped?() }
            }
        }
    }
}

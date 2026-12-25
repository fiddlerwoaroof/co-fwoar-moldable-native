import MoldableCore
import SwiftUI
import WebKit

// The server's own HTML of what is being shown, in a web view over the native drawing.
// The web view is given no network address: its pages have a scheme of their own, and
// every request under it — the page, its scripts and styles, what its scripts ask the
// server — is answered through the session's transport. So it travels as everything else
// the app asks does (over Iroh where the app is connected so, where no browser could
// reach the server at all) and under the app's token, which the page never sees.

/// The addresses a web view is given for a server's pages, and what is made of a request
/// under them.
public enum ServerPages {
    /// The scheme the web view's pages have: answered by the transport, not the network.
    public static let scheme = "moldable-server"

    /// The web view's address for an address of the server's ("/ui/tickets?ticket=…#a").
    public static func url(for address: String) -> URL? {
        URL(string: scheme + "://server" + (address.hasPrefix("/") ? address : "/" + address))
    }

    /// A web view's request as the transport is asked it, or nil where it is not one of
    /// the server's pages.
    public static func request(_ asked: URLRequest) -> ServerRequest? {
        guard let url = asked.url, url.scheme == scheme,
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        return ServerRequest(
            method: asked.httpMethod ?? "GET",
            path: parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath,
            query: parts.percentEncodedQuery,
            headers: asked.allHTTPHeaderFields ?? [:],
            body: asked.httpBody ?? asked.httpBodyStream.map(read))
    }

    /// An answer as the web view is given it: the status and headers the server sent,
    /// without those that described the bytes on the wire (the body arrives inflated).
    /// Its length is said only where it is known before the body is handed over: an
    /// answer still arriving (a stream of events) says none, and is read to its end.
    public static func response(to url: URL, _ answer: HTTPArriving) -> HTTPURLResponse? {
        let wire: Set<String> = ["content-encoding", "content-length", "transfer-encoding", "connection"]
        var headers = answer.headers.filter { !wire.contains($0.key.lowercased()) }
        if let length = answer.length { headers["content-length"] = String(length) }
        return HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: headers)
    }

    /// The same of an answer had whole.
    public static func response(to url: URL, _ answer: HTTPAnswer) -> HTTPURLResponse? {
        response(to: url, HTTPArriving(whole: answer))
    }

    /// A body handed over as a stream, read to its end: until a read says there is no
    /// more, never while it says bytes are available — a web view's file body says it has
    /// none before its first read, and was sent empty (ticket 256e29fc).
    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

/// Answers the web view's requests for the server's pages through a transport, each as
/// it arrives: the head when it comes, then each piece of the body (a stream of events
/// event by event — `/api/follow`'s, which lasts as long as the page follows anything).
@MainActor
final class ServerSchemeHandler: NSObject, WKURLSchemeHandler {
    private let transport: Transport
    /// The requests still wanted: one the web view stopped is told nothing more (WebKit
    /// raises an exception for a task told anything after it stopped), and its answer is
    /// let go of — the carrier stops it (over Iroh, the stream is stopped).
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(transport: Transport) { self.transport = transport }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let asked = ServerPages.request(task.request) else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        let key = ObjectIdentifier(task)
        let transport = self.transport
        running[key] = Task { @MainActor [weak self] in
            // (each time the task is about to be told something: whether it is still wanted)
            do {
                let answer = try await transport.arriving(asked)
                guard self?.wanted(key) == true else { return }
                guard let response = ServerPages.response(to: url, answer) else {
                    if self?.over(key) == true { task.didFailWithError(URLError(.badServerResponse)) }
                    return
                }
                task.didReceive(response)
                for try await piece in answer.body {
                    guard self?.wanted(key) == true else { return }
                    task.didReceive(piece)
                }
                if self?.over(key) == true { task.didFinish() }
            } catch {
                if self?.over(key) == true { task.didFailWithError(error) }
            }
        }
    }

    /// Whether a request is still wanted.
    private func wanted(_ key: ObjectIdentifier) -> Bool { running[key] != nil && !Task.isCancelled }

    /// Whether a request is still wanted, now that it is over: no longer running either way.
    private func over(_ key: ObjectIdentifier) -> Bool { running.removeValue(forKey: key) != nil && !Task.isCancelled }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}

/// The web view and what is said of it: its title, whether it can go back, why it failed.
@MainActor
@Observable
final class ServerPage: NSObject, WKNavigationDelegate {
    @ObservationIgnored let web: WKWebView
    var title = ""
    var canGoBack = false
    var loading = false
    var failed: String?

    init(transport: Transport) {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(ServerSchemeHandler(transport: transport), forURLScheme: ServerPages.scheme)
        // nothing of it outlasts the view: no cookies or storage kept on the device
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = true
    }

    func open(_ address: String) {
        guard let url = ServerPages.url(for: address) else {
            failed = "not an address of the server's: \(address)"
            return
        }
        failed = nil
        loading = true
        web.load(URLRequest(url: url))
    }

    private func settle() {
        loading = web.isLoading
        canGoBack = web.canGoBack
        title = web.title ?? ""
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        failed = nil
        loading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { settle() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { settle() }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        settle()
        if (error as? URLError)?.code != .cancelled { failed = plainly(error) }
    }

    /// The server's pages stay in the view; a link out of them opens where links do.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .cancel }
        if scheme == ServerPages.scheme || scheme == "about" || scheme == "blob" || scheme == "data" { return .allow }
        if action.targetFrame?.isMainFrame ?? true {
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #else
            await UIApplication.shared.open(url)
            #endif
        }
        return .cancel
    }
}

#if os(macOS)
private struct ServerWebView: NSViewRepresentable {
    let page: ServerPage
    func makeNSView(context: Context) -> WKWebView { page.web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
private struct ServerWebView: UIViewRepresentable {
    let page: ServerPage
    func makeUIView(context: Context) -> WKWebView { page.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif

/// The server's HTML of an address, with a bar to go back in it, load it again and close.
public struct HTMLVersion: View {
    let address: String
    @State private var page: ServerPage
    @Environment(\.dismiss) private var dismiss

    @MainActor public init(session: Session, address: String) {
        self.address = address
        _page = State(initialValue: ServerPage(transport: session.transport))
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                ServerWebView(page: page)
                if let failed = page.failed {
                    ContentUnavailableView(
                        "Couldn't open the HTML version", systemImage: "globe", description: Text(failed)
                    )
                    .background()
                }
            }
            .navigationTitle(page.title.isEmpty ? "HTML Version" : page.title)
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if page.loading { ProgressView().controlSize(.small) }
                    Button("Back", systemImage: "chevron.backward") { page.web.goBack() }
                        .disabled(!page.canGoBack)
                    Button("Reload", systemImage: "arrow.clockwise") {
                        if page.web.url == nil { page.open(address) } else { page.web.reload() }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 900, idealWidth: 1100, minHeight: 640, idealHeight: 800)
        #endif
        .task { page.open(address) }
    }
}

extension Session {
    /// The address of what is being shown, as the server's own pages have it.
    public var htmlAddress: String { address ?? name.map { "/ui/" + $0 } ?? "/" }
}

extension View {
    /// Over this view, when asked: the server's HTML of what the session shows, read
    /// through the session's transport.
    public func htmlVersion(isPresented: Binding<Bool>, session: Session) -> some View {
        sheet(isPresented: isPresented) { HTMLVersion(session: session, address: session.htmlAddress) }
    }
}

extension BarItem {
    /// The bar's button that asks for the HTML version. A session reading its offline
    /// copy has no server to ask.
    @MainActor public static func htmlVersion(session: Session, show: @escaping @MainActor () -> Void) -> BarItem {
        .button(
            id: "moldable.html", title: "HTML Version", systemImage: "globe",
            help: "Show this as the server's web page", enabled: !session.offline, action: show)
    }
}

import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// A server whose followed sources stream what the test says (POST /api/follow, as
/// Server-Sent Events): each stream asked for is one the test feeds, or fails.
final class Following: Transport, @unchecked Sendable {
    let inner: Transport
    var trees = 0
    var asked: [(path: String, body: JSON)] = []
    var feeds: [AsyncThrowingStream<JSON, Error>.Continuation] = []
    /// How many of the streams asked for fail before any is opened.
    var failing = 0
    var ended = 0
    init(_ inner: Transport) { self.inner = inner }
    func listing() async throws -> [UIEntry] { try await inner.listing() }
    func snapshot() async throws -> String { try await inner.snapshot() }
    func library() async throws -> [String: String] { try await inner.library() }
    func panes(name: String, state: JSON) async throws -> PaneTree {
        trees += 1
        return try await inner.panes(name: name, state: state)
    }
    func stream(_ path: String, _ body: JSON) async throws -> AsyncThrowingStream<JSON, Error> {
        asked.append((path, body))
        if failing > 0 {
            failing -= 1
            throw URLError(.networkConnectionLost)
        }
        let (stream, feed) = AsyncThrowingStream<JSON, Error>.makeStream()
        feed.onTermination = { [weak self] _ in self?.ended += 1 }
        feeds.append(feed)
        return stream
    }
}

/// A view whose source says :follow is kept current while it is shown, by the core's
/// answer to each event of its stream; a page — whatever follows nothing — is not
/// (ticket:2144b401, facts#5fb6d146, facts#7ac442e1).
@MainActor
final class FollowTests: XCTestCase {
    static let queue = """
        {:ui/title "Q"
         :ui/sources {:titles {:query [:find ?t :where [?p :object/title ?t]] :follow true}
                      :count  {:query [:find (count ?p) :where [?p :object/title _]] :follow true}
                      :still  {:query [:find ?t :where [?p :object/title ?t]]}}
         :ui/layout [:stack
                     [:table {:source :titles :title "Titles"}]
                     [:stat {:source :count :label "objects"}]
                     [:list {:source :still}]
                     [:text "Words, which are read: never followed."]]}
        """

    private func session() async throws -> (Session, Following) {
        let inputs = try Fixtures.inputs
        let server = Following(
            LocalTransport(
                core: try Fixtures.core(), documents: ["q": ("Q", Self.queue)],
                snapshot: try XCTUnwrap(inputs["snapshot"]).serialized,
                library: (inputs["library"]?.object ?? [:]).compactMapValues(\.string)))
        let s = Session(transport: server, core: Core())
        s.followRetry = .milliseconds(10)
        s.followRetryMost = .milliseconds(40)
        await s.show("q")
        return (s, server)
    }

    private func children(_ s: Session) throws -> [JSON] {
        try XCTUnwrap(s.tree?.root?.children)
    }

    /// Wait (a little) for `holds`.
    private func until(_ what: String, _ holds: () -> Bool) async throws {
        for _ in 0..<200 where !holds() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(holds(), what)
    }

    func testAFollowedViewIsDrawnAgainFromItsRowsWithNoReload() async throws {
        let (s, server) = try await session()
        let panes = try children(s)
        let table = panes[0]
        XCTAssertEqual(table.tag, "table")
        let rows = try XCTUnwrap(table["rows"]?.array)
        XCTAssertFalse(rows.isEmpty)

        let said = await s.followAsked(table)
        let asked = try XCTUnwrap(said, "a view whose source is followed says what to ask")
        XCTAssertEqual(asked["path"]?.string, "/api/follow")
        XCTAssertEqual(asked["body"]?["view"]?.string, "table")
        XCTAssertEqual(asked["body"]?["query"]?.string, table["source"]?["query"]?.string)

        let trees = server.trees
        var drawn: [JSON] = []
        let following = Task {
            for await next in s.following(table, asked: asked) { drawn.append(next) }
        }
        try await until("the stream is asked for") { server.feeds.count == 1 }
        // what the server sends first is what is drawn: nothing to draw
        server.feeds[0].yield(["columns": ["?t"], "rows": .array(rows), "cells": .array(rows)])
        server.feeds[0].yield(["type": "alive"])
        // then the rows change: an object more
        let more = rows + [["Hedy Lamarr"]]
        server.feeds[0].yield(["columns": ["?t"], "rows": .array(more), "cells": .array(more)])
        try await until("the pane is made again") { drawn.count == 1 }
        XCTAssertEqual(drawn[0]["rows"]?.array, more, "the native pane holds the rows as they now are")
        XCTAssertEqual(drawn[0]["title"], table["title"], "and all else of the pane as it was")
        XCTAssertEqual(server.trees, trees, "and nothing was asked again: no reload of the UI")

        // gone from the screen: the stream is let go
        following.cancel()
        try await until("the stream is ended when the view goes") { server.ended == 1 }
    }

    func testAStatFollowsAndAStreamThatFailsIsAskedForAgain() async throws {
        let (s, server) = try await session()
        let stat = try children(s)[1]
        XCTAssertEqual(stat.tag, "stat")
        let said = await s.followAsked(stat)
        let asked = try XCTUnwrap(said)
        server.failing = 2
        var drawn: [JSON] = []
        let following = Task {
            for await next in s.following(stat, asked: asked) { drawn.append(next) }
        }
        try await until("asked again after each failure") { server.feeds.count == 1 }
        XCTAssertEqual(server.asked.count, 3)
        server.feeds[0].yield(["rows": [[42]], "cells": [["42"]]])
        try await until("drawn from what came") { drawn.count == 1 }
        XCTAssertEqual(drawn[0]["value"], 42)
        // a stream the server ends is asked for again
        server.feeds[0].finish()
        try await until("asked for again once it ended") { server.feeds.count == 2 }
        following.cancel()
    }

    func testWhatFollowsNothingIsNotFollowed() async throws {
        let (s, server) = try await session()
        let panes = try children(s)
        let unfollowed = await s.followAsked(panes[2])
        let words = await s.followAsked(panes[3])
        XCTAssertNil(unfollowed, "a view whose source is not followed")
        XCTAssertNil(words, "text, which is read: never followed")
        XCTAssertNil(panes[3]["follow"])
        XCTAssertTrue(server.asked.isEmpty)
    }

    /// On the screen: the view follows while it is shown, is drawn again as its rows
    /// change, and lets the stream go when it is no longer shown.
    func testOnTheScreenAFollowedViewChangesAsItsRowsDo() async throws {
        let (s, server) = try await session()
        let table = try children(s)[0]
        let rows = try XCTUnwrap(table["rows"]?.array)
        let ctx = PaneContext(session: s, manager: .standard())
        let host = NSHostingView(rootView: ctx.draw(table).frame(width: 500))
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 500, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        try await until("shown, it follows its source") { server.feeds.count == 1 }
        let trees = server.trees
        let before = host.fittingSize.height
        let more = rows + (1...6).map { JSON.array([.string("Someone \($0)")]) }
        server.feeds[0].yield(["columns": ["?t"], "rows": .array(more), "cells": .array(more)])
        try await until("drawn again, taller by its rows") { host.fittingSize.height > before }
        XCTAssertEqual(server.trees, trees, "and the UI was not asked for again")
        window.contentView = nil
        window.close()
        try await until("gone from the screen, the stream is let go") { server.ended == 1 }
    }
}

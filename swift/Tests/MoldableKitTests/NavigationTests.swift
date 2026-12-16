import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// Addresses followed through a route table: what each shows, the history, what an effect
/// says of where it is, overlapping navigations.
@MainActor
final class NavigationTests: XCTestCase {
    func session() async throws -> Session { try await routedSession() }

    func testAnAddressGoesThroughTheRouteTable() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/" "show-home"] ["/ui/{name*}" "show-ui"] ["/{page*}" "show-page"]]}]}
            """
        var shown: [String] = []
        s.handle("show-page") { _, arg in
            shown.append(arg?.text ?? "?"); return true
        }

        await s.follow("/ui/browse")
        XCTAssertEqual(s.name, "browse", "show-ui is the session's own effect")
        await s.follow("/babbage#works")
        XCTAssertEqual(shown, ["babbage"], "show-page is the application's")
        XCTAssertEqual(s.fragment, "works", "the fragment is pointed at")
        await s.follow("/wp:Ada_Lovelace")
        XCTAssertEqual(shown.last, "wp:Ada_Lovelace")
        let outside = await s.follow("https://example.org/x")
        XCTAssertFalse(outside, "an address outside the application is the host's to open")
    }

    /// A page that is slow to come (over Iroh, say), overtaken by the next one followed,
    /// does not write its address when it ends: the address stays what is shown (it sent
    /// a phone from the sidebar back to the page, and the sidebar marked the wrong row).
    func testAnAddressOvertakenDoesNotWriteItsAddress() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        var release: CheckedContinuation<Void, Never>?
        s.handle("show-page") { _, arg in
            if arg?.text == "slow" { await withCheckedContinuation { release = $0 } }
            return true
        }
        let slow = Task { await s.follow("/slow") }
        while release == nil { await Task.yield() }
        await s.follow("/fast")
        XCTAssertEqual(s.address, "/fast")
        release?.resume()
        _ = await slow.value
        XCTAssertEqual(s.address, "/fast", "the slow one, overtaken, leaves the address alone")
        await s.goBack()
        XCTAssertEqual(s.address, "/fast", "and is no place to go back to: it was never shown")
    }

    /// What a phone shows follows one thing: a navigation beginning. Following, back and
    /// forward each count one; a redraw (after a write, a retry, a background load) does
    /// not, so it never takes the reader off the sidebar.
    func testOnlyANavigationCountsAsOne() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        s.handle("show-page") { _, _ in true }
        let start = s.navigation
        await s.redraw()
        XCTAssertEqual(s.navigation, start, "a redraw is no navigation")
        await s.follow("/a")
        XCTAssertEqual(s.navigation, start + 1)
        await s.follow("/b")
        await s.goBack()
        await s.goForward()
        XCTAssertEqual(s.navigation, start + 4)
        await s.redraw()
        XCTAssertEqual(s.navigation, start + 4)
        await s.follow("#a-place")
        XCTAssertEqual(s.navigation, start + 4, "pointing at a place on the page is no navigation")
    }

    /// An effect may say where what it showed really is (a note's address is its
    /// page's): the address followed becomes that one, with no step of its own in the
    /// history; and a fragment is pointed at decoded.
    func testAnEffectReplacesTheAddressFollowed() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        s.handle("show-page") { s, arg in
            let ref = arg?.text ?? ""
            if ref.hasPrefix("ann:") { s.shown(at: "/noted#" + ref) }
            return true
        }
        await s.follow("/a")
        await s.follow("/ann:x")
        XCTAssertEqual(s.address, "/noted#ann:x")
        XCTAssertEqual(s.backList, ["/a"], "the note's own address is no step back")
        XCTAssertEqual(s.fragment, "ann:x")
        await s.follow("/b#ann%3Ay")
        XCTAssertEqual(s.address, "/b#ann%3Ay", "kept as written")
        XCTAssertEqual(s.fragment, "ann:y", "pointed at decoded")
        await s.follow("/c")
        XCTAssertEqual(s.address, "/c", "a replacement holds for its own navigation only")
    }

    /// Only a command the route table has a row for is routing. One with no row shows
    /// what it shows and leaves the address, the history and the navigation (what moves a
    /// phone from the sidebar to the page) as they are; an effect saying where it is,
    /// outside a routed command, changes nothing. A routed command run from a tap counts
    /// as a navigation and writes its address. What is presented leaves nothing of the UI
    /// before it, and a UI's state is read from the query of the address followed.
    func testOnlyARoutedCommandIsRouting() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/ui/{name}" "show-ui"] ["/{page*}" "show-page"]]}]}
            """
        s.handle("show-page") { _, _ in true }
        var queried: [String: String] = [:]
        s.handle("show-ui") { s, _ in
            queried = s.query; return true
        }
        await s.follow("/a")
        let at = s.navigation
        s.shown(at: "/elsewhere")
        await s.present(PaneTree(["title": "Made", "root": ["tag": "made", "kind": "control"], "table": s.tree?.table ?? [:]]))
        XCTAssertNil(s.name, "no UI by name is shown")
        XCTAssertEqual(s.state, [:])
        XCTAssertEqual(s.address, "/a", "what has no route is no address")
        XCTAssertEqual(s.backList, [])
        XCTAssertEqual(s.navigation, at, "nor a navigation")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        await s.run(["show-ui", .value("own")])
        XCTAssertEqual(s.navigation, at, "a command with no row in the table is not routing")
        XCTAssertEqual(s.address, "/a")
        await s.run(["show-page", "b"])
        XCTAssertEqual(s.navigation, at + 1, "a routed command is a navigation")
        XCTAssertEqual(s.address, "/b")
        XCTAssertEqual(s.backList, ["/a"])
        XCTAssertNil(s.visit)
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/ui/{name}" "show-ui"] ["/{page*}" "show-page"]]}]}
            """
        let said1 = await s.queryItems(of: "/graph?q=%5B%3Afind+%3Fe%5D&in=a%20b&in=c")
        XCTAssertEqual(said1, ["q": "[:find ?e]", "in": "c"])
        await s.follow("/ui/browse?entity=x#here")
        XCTAssertEqual(s.address, "/ui/browse?entity=x#here", "a followed address keeps its query")
        XCTAssertEqual(queried, ["entity": "x"])
        XCTAssertEqual(s.query, [:], "the query is the navigation's only")

        s.handle("show-ui") { s, arg in
            if let name = arg?.text { await s.show(name, state: s.queryState) }
            return true
        }
        await s.follow("/ui/own")
        await s.run(["set-slot", "who", .value("grace")])
        XCTAssertEqual(
            s.address, "/ui/own?path=ada%7Clondon&who=%3Dgrace",
            "standalone UI state changes sync the address bar via stateQuery")
        await s.addressed("/fallback", history: nil)
        XCTAssertEqual(s.address, "/fallback")
    }

    /// Two navigations at once (a slow page, then another tapped): each reads its own
    /// query, the later one's address is shown, and nothing of the earlier one — where it
    /// said it was, what it carried — is left for what comes after.
    func testOverlappingNavigationsKeepToThemselves() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        var slowQuery: [String: String]?
        var fastQuery: [String: String]?
        s.handle("show-page") { s, arg in
            if arg?.text == "slow" {
                s.shown(at: "/elsewhere")
                try? await Task.sleep(nanoseconds: 100_000_000)
                slowQuery = s.query
            } else {
                fastQuery = s.query
            }
            return true
        }
        await s.follow("/start")
        async let slow: Bool = s.follow("/slow?a=1")
        try await Task.sleep(nanoseconds: 20_000_000)
        await s.follow("/fast?b=2")
        _ = await slow
        XCTAssertEqual(fastQuery, ["b": "2"])
        XCTAssertEqual(slowQuery, [:], "an overtaken navigation reads no query")
        XCTAssertEqual(s.address, "/fast?b=2", "the later one is shown, not where the earlier said")
        XCTAssertNil(s.visit)
        XCTAssertEqual(s.query, [:])
        await s.follow("/next")
        XCTAssertEqual(s.address, "/next")
        XCTAssertEqual(s.backList, ["/start", "/fast?b=2"])
    }

    /// An address an effect replaced with the one already shown is not a step of its own.
    func testNoStepBackToTheAddressShown() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        s.handle("show-page") { s, arg in
            if arg?.text == "ann:x" { s.shown(at: "/p#ann:x") }
            return true
        }
        await s.follow("/o")
        await s.follow("/p#ann:x")
        await s.follow("/ann:x")
        XCTAssertEqual(s.address, "/p#ann:x")
        XCTAssertEqual(s.backList, ["/o"], "the note's address is the one shown: no step")
    }

    func testUIStateChangesPushQueryHistoryAndRoundTripAcrossBackForwardAndFragments() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame"
             :ui/layout [:router {:routes [["/m/ingest" "show-ui" {:name "own"}]
                                          ["/ui/{name}" "show-ui"]
                                          ["/{page*}" "show-page"]]}]}
            """
        s.handle("show-ui") { s, arg in
            if let name = arg?.text { await s.show(name, state: s.queryState) }
            return true
        }
        s.handle("show-page") { _, _ in true }

        // Cross-page percent-encoded fragments keep raw address while decoding session.fragment:
        await s.follow("/b#sec%20two")
        XCTAssertEqual(s.address, "/b#sec%20two")
        XCTAssertEqual(s.fragment, "sec two")

        // State changes on /ui/<name> push query history and round-trip on Back/Forward:
        await s.follow("/ui/own")
        XCTAssertEqual(s.address, "/ui/own")
        await s.run(["set-slot", "who", .value("grace")])
        XCTAssertEqual(s.address, "/ui/own?path=ada%7Clondon&who=%3Dgrace")
        XCTAssertEqual(s.backList, ["/b#sec%20two", "/ui/own"])
        await s.goBack()
        XCTAssertEqual(s.address, "/ui/own")
        XCTAssertEqual(s.state["who"], .string("ada"))
        await s.goForward()
        XCTAssertEqual(s.address, "/ui/own?path=ada%7Clondon&who=%3Dgrace")
        XCTAssertEqual(s.state["who"], .slotValue("grace"))

        // Fragment-bearing /ui/<name>#top also pushes updated query on state change:
        await s.follow("/ui/own#top")
        await s.run(["set-slot", "who", .value("ada")])
        XCTAssertEqual(s.address, "/ui/own?path=ada%7Clondon&who=%3Dada")

        // Aliased show-ui route (/m/ingest) resolves its route path cleanly:
        await s.follow("/m/ingest")
        XCTAssertEqual(s.address, "/m/ingest")
        await s.run(["set-slot", "who", .value("turing")])
        XCTAssertEqual(s.address, "/m/ingest?path=ada%7Clondon&who=%3Dturing")
    }
}

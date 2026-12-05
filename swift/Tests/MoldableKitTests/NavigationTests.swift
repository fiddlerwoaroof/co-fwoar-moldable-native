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
            shown.append(arg?.string ?? "?"); return true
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
            if arg?.string == "slow" { await withCheckedContinuation { release = $0 } }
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
            let ref = arg?.string ?? ""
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

    /// What is shown with no address of its own leaves nothing of the UI before it to be
    /// redrawn or acted on; a command with no route that shows something is a step in the
    /// history all the same; and a UI's state travels in its address, read back when the
    /// address is followed.
    func testWhatIsShownWithoutARouteIsAStepAndAUIsStateIsInItsAddress() async throws {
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
        // (the frame's table, which a presented tree inherits in the app, is the shown UI's here)
        s.present(PaneTree(["title": "Made", "root": ["tag": "made", "kind": "control"], "table": s.tree?.table ?? [:]]))
        XCTAssertNil(s.name, "no UI by name is shown")
        XCTAssertEqual(s.state, [:])
        s.shown(at: nil)
        XCTAssertNil(s.address, "an answer coming in has no address")
        XCTAssertEqual(s.backList, ["/a"], "but back is where it was asked")
        await s.goBack()
        XCTAssertEqual(s.address, "/a")
        s.shown(at: Session.address(ui: "inspect", state: ["path": "a b"]))
        XCTAssertEqual(s.address, "/ui/inspect?path=a%20b")
        XCTAssertEqual(s.backList, ["/a"])
        await s.goBack()
        await s.goForward()
        XCTAssertEqual(queried, ["path": "a b"], "the state read back from the address")
        XCTAssertEqual(s.address, "/ui/inspect?path=a%20b")
        XCTAssertEqual(s.query, [:], "the query is the navigation's only")
        XCTAssertEqual(Session.queryItems(of: "/graph?q=%5B%3Afind+%3Fe%5D&in=a%20b&in=c"), ["q": "[:find ?e]", "in": "c"])
        await s.follow("/ui/browse?entity=x#here")
        XCTAssertEqual(s.address, "/ui/browse?entity=x#here", "a followed address keeps its query")
        XCTAssertEqual(queried, ["entity": "x"])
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
            if arg?.string == "slow" {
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

    /// Back from what had no address of its own to the page it was asked from is no step
    /// back to that page itself; an address an effect replaced is not a step of its own.
    func testNoStepBackToTheAddressShown() async throws {
        let s = try await session()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        s.handle("show-page") { s, arg in
            if arg?.string == "ann:x" { s.shown(at: "/p#ann:x") }
            return true
        }
        await s.follow("/o")
        await s.follow("/p#ann:x")
        await s.follow("/ann:x")
        XCTAssertEqual(s.address, "/p#ann:x")
        XCTAssertEqual(s.backList, ["/o"], "the note's address is the one shown: no step")
        s.shown(at: nil)  // a question asked from /p#ann:x
        await s.follow("/p#ann:x")
        XCTAssertEqual(s.address, "/p#ann:x")
        XCTAssertEqual(s.backList, ["/o"])
    }
}

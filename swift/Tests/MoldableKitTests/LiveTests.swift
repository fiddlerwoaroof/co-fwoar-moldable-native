import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// Live data (`Session+Live.swift`): what provides it says its name in its pane, the
/// session answers for it, and what follows it marks its own entries by key.
@MainActor
final class LiveTests: XCTestCase {
    /// What is shown is the router's live data: the frame's router says the name it goes
    /// by, the links say they follow it, and the core says its rows for the address — the
    /// sidebar and a row of links mark by them (`Session.marked`).
    func testTheSidebarAndLinksMarkWhatTheRouterSaysIsShown() async throws {
        let s = try await routedSession()
        let m = FrameManager.standard()
        m.registerSidebar("drawers") { pane in
            let items = (pane["items"]?.array ?? []).map { item in
                SidebarItem(title: AttributedString(item["title"]?.string ?? ""), address: item["href"]?.string ?? "")
            }
            return [SidebarSection(title: "Concepts", items: items)]
        }
        let links: JSON = [
            ["Home", "/index", "ui:main"], ["UIs", "/ui", "route:ui"], ["In", "/m/ingest", "route:ingest"],
            ["Graph", "/graph", "route:graph"],
        ]
        let aside: JSON = [
            "tag": "sidebar",
            "children": [
                ["tag": "links", "follows": "route/current", "props": ["items": links]],
                ["tag": "drawers", "items": [["title": "Alpha", "href": "/alpha"], ["title": "Beta", "href": "/beta"]]],
            ],
        ]
        let frame = """
            {:ui/title "Frame"
             :ui/layout [:stack {}
                         [:router {:as :route
                                   :routes [["/" "show-ui" {:name "main"}]
                                            ["/ui" "show-ui" {:name ""}]
                                            ["/ui/{name*}" "show-ui"]
                                            ["/m/ingest" "show-ui" {:name "ingest"}]
                                            ["/graph" "show-ui" {:name "graph"}]
                                            ["/{page*}" "show-page"]]}]]}
            """
        s.frame = frame
        s.frameTree = try s.core.panes(source: frame)
        XCTAssertEqual(s.frameTree?.behaviour("router")?["live"]?.string, "route/current", "the router's pane says its live name")

        s.address = "/"
        XCTAssertEqual(s.followed("route/current"), ["ui:main", "route:ui"])
        XCTAssertEqual(
            FrameParts.shownAddress(in: aside, session: s, manager: m), "/index",
            "home: the link the router's data names by its key, the most particular row first")
        s.address = "/beta#notes"
        XCTAssertNil(
            FrameParts.shownAddress(in: aside, session: s, manager: m),
            "an item that follows nothing is not marked, whatever its address: followers follow keys only")
        s.address = "/graph?q=%5B%3Afind+%3Fe%5D"
        XCTAssertEqual(
            s.followed("route/current"), ["route:graph", "ui:graph", "route:ui"],
            "a route at a fixed address is called by its last segment, first")
        XCTAssertEqual(FrameParts.shownAddress(in: aside, session: s, manager: m), "/graph", "across the address's query")
        s.address = "/ui/tickets?ticket=12f99dd3"
        XCTAssertEqual(FrameParts.shownAddress(in: aside, session: s, manager: m), "/ui", "a UI is of the part the UIs link is keyed by")
        s.address = "/m/ingest"
        XCTAssertEqual(s.followed("route/current"), ["route:ingest", "ui:ingest", "route:ui"])
        XCTAssertEqual(
            FrameParts.shownAddress(in: aside, session: s, manager: m), "/m/ingest",
            "the route's own link, not the UIs': the most particular row an item is called by (facts#1505cace)")
        s.address = "/ui/ingest"
        XCTAssertEqual(FrameParts.shownAddress(in: aside, session: s, manager: m), "/ui", "the same UI at the address every UI has")
        s.address = "/unlisted"
        XCTAssertEqual(s.followed("route/current"), [], "a page is the application's to say: the framework's core says none")
        XCTAssertNil(FrameParts.shownAddress(in: aside, session: s, manager: m))

        // the same links drawn as a row (no native sidebar): marked by the same rule
        let linksPane: JSON = [
            "tag": "links",
            "follows": "route/current",
            "props": ["items": [["Home", "/index", "ui:main"], ["UIs", "/ui", "route:ui"], ["Graph", "/graph", "route:graph"]]],
        ]
        s.address = "/ui/browse#sec"
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, session: s), "/ui")
        s.address = "/"
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, session: s), "/index")
        var unfollowing = linksPane
        if case .object(var o) = unfollowing {
            o["follows"] = nil
            unfollowing = .object(o)
        }
        XCTAssertNil(LinksPane.activeAddress(in: unfollowing, session: s), "links that follow nothing mark nothing")

        // what the application says itself outranks what the port works out, and is taken back
        s.publish("route/current", [[.string("route:graph")]])
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, session: s), "/graph")
        s.publish("route/current", nil)
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, session: s), "/index")
    }

    /// The other live sources the framework has: the heading being read (a
    /// `:scroll-observer`'s `:reading`) and the commands that take a place in a toolbar
    /// (a `:commands`' `:toolbar`), each asked of the pane that says the name.
    func testLiveSourcesAreAnsweredForThePanesThatProvideThem() async throws {
        let s = try await routedSession()
        await s.show("live")
        XCTAssertEqual(s.publisher(of: "scroll/reading")?.tag, "scroll-observer")
        XCTAssertEqual(s.publisher(of: "commands/toolbar")?.tag, "commands")
        XCTAssertNil(s.publisher(of: "nothing/here"))
        XCTAssertEqual(s.rows(of: "nothing/here"), [])
        XCTAssertEqual(s.rows(of: nil), [])

        XCTAssertEqual(s.followed("scroll/reading"), [], "nothing is being read before a heading says where it is")
        s.heading("1815", isAt: -20)
        s.heading("1906", isAt: 400)
        XCTAssertEqual(s.followed("scroll/reading"), ["1815"])
        XCTAssertTrue(s.follows("scroll/reading", "1815"))
        XCTAssertFalse(s.follows("scroll/reading", "1906"))
        s.heading("1906", isAt: 10)
        XCTAssertEqual(s.followed("scroll/reading"), ["1906"])
        s.heading("elsewhere", isAt: 50)
        XCTAssertEqual(s.followed("scroll/reading"), [], "a heading the observer does not watch is not its to name")

        // a follower drawn from the rows (the toolbar) reads the rows themselves: the
        // commands of the table in force that name a toolbar group, as the core has them
        let table = try XCTUnwrap(s.commandTable)
        XCTAssertEqual(s.rows(of: "commands/toolbar"), try s.core.toolbar(table: table))
        XCTAssertEqual(
            s.rows(of: "commands/toolbar").compactMap { $0.first?.string },
            TableCommand.toolbarGroups(in: table).flatMap { TableCommand.toolbarGroup($0, in: table) }.map(\.name),
            "the rows are the commands the platform's toolbar is made of")
        let toolbar = try XCTUnwrap(s.tree?.root?.children.first { $0.tag == "toolbar" })
        XCTAssertEqual(toolbar["follows"]?.string, "commands/toolbar")
        XCTAssertEqual(toolbar["rows"]?.string, "toolbar", "a follower drawn from the rows says the kind")
        XCTAssertNil(toolbar["html"], "and has nothing drawn in its place")

        // an application's own component answers the same way
        s.provide(live: "commands") { _, _ in [[.string("mine")]] }
        XCTAssertEqual(s.followed("commands/toolbar"), ["mine"])
    }
}

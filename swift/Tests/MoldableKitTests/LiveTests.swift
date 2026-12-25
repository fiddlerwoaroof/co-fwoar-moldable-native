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
        s.frameTree = try await s.room.ask { try $0.panes(source: frame) }
        await s.settled()
        XCTAssertEqual(s.frameTree?.behaviour("router")?["live"]?.string, "route/current", "the router's pane says its live name")

        func go(_ address: String) async {
            s.address = address
            await s.settled()
        }
        await go("/")
        XCTAssertEqual(s.followed("route/current"), ["ui:main", "route:ui"])
        XCTAssertEqual(
            FrameParts.shownAddress(in: aside, session: s, manager: m), "/index",
            "home: the link the router's data names by its key, the most particular row first")
        await go("/beta#notes")
        XCTAssertNil(
            FrameParts.shownAddress(in: aside, session: s, manager: m),
            "an item that follows nothing is not marked, whatever its address: followers follow keys only")
        await go("/graph?q=%5B%3Afind+%3Fe%5D")
        XCTAssertEqual(
            s.followed("route/current"), ["route:graph", "ui:graph", "route:ui"],
            "a route at a fixed address is called by its last segment, first")
        XCTAssertEqual(FrameParts.shownAddress(in: aside, session: s, manager: m), "/graph", "across the address's query")
        await go("/ui/tickets?ticket=12f99dd3")
        XCTAssertEqual(FrameParts.shownAddress(in: aside, session: s, manager: m), "/ui", "a UI is of the part the UIs link is keyed by")
        await go("/m/ingest")
        XCTAssertEqual(s.followed("route/current"), ["route:ingest", "ui:ingest", "route:ui"])
        XCTAssertEqual(
            FrameParts.shownAddress(in: aside, session: s, manager: m), "/m/ingest",
            "the route's own link, not the UIs': the most particular row an item is called by (facts#1505cace)")
        await go("/ui/ingest")  // the same UI at the address every UI has: called by its own row (facts#e641ca8b)
        XCTAssertEqual(s.followed("route/current"), ["route:ingest", "ui:ingest", "route:ui"])
        await go("/unlisted")
        XCTAssertEqual(s.followed("route/current"), [], "a page is the application's to say: the framework's core says none")
        XCTAssertNil(FrameParts.shownAddress(in: aside, session: s, manager: m))

        // the same links drawn as a row (no native sidebar): marked by the same rule
        let linksPane: JSON = [
            "tag": "links",
            "follows": "route/current",
            "props": ["items": [["Home", "/index", "ui:main"], ["UIs", "/ui", "route:ui"], ["Graph", "/graph", "route:graph"]]],
        ]
        await go("/ui/browse#sec")
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, session: s), "/ui")
        await go("/")
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, session: s), "/index")
        let unfollowing = JSON.object((linksPane.object ?? [:]).filter { $0.key != "follows" })
        XCTAssertNil(LinksPane.activeAddress(in: unfollowing, session: s), "links that follow nothing mark nothing")

        // what the application says itself outranks what the port works out, and is taken back
        s.publish("route/current", [[.string("route:graph")]])
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, session: s), "/graph")
        s.publish("route/current", nil)
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, session: s), "/index")
    }

    /// UIs, then Tickets (facts#65006850): the screen a link or a command from the list of
    /// UIs brings is shown at its own address — the route table read from command to
    /// address takes the most specific row, the one that fixes the name, `/m/tickets`, not
    /// the first that fits, `/ui/{name*}` — so the sidebar marks Tickets, and Back and
    /// Forward mark what they bring, all from the session's address. A typed or old
    /// `/ui/tickets` shows Tickets and marks Tickets too, and stays as it was typed
    /// (facts#71a7880d, facts#e641ca8b).
    func testTheSidebarMarksTheScreenALinkBroughtAndWhatBackBrings() async throws {
        let s = try await routedSession()
        // (each UI is drawn by one document of the fixtures': what is at stake is the address)
        s.handle("show-ui") { s, _ in
            await s.show("live")
            return true
        }
        await s.show("live")
        let m = FrameManager.standard()
        let aside: JSON = [
            "tag": "sidebar",
            "children": [
                [
                    "tag": "links", "follows": "route/current",
                    "props": [
                        "items": [
                            ["UIs", "/ui", "route:ui"], ["Ingest", "/m/ingest", "route:ingest"],
                            ["Tickets", "/m/tickets", "route:tickets"],
                        ]
                    ],
                ]
            ],
        ]
        let frame = """
            {:ui/title "Frame"
             :ui/layout [:stack {}
                         [:router {:as :route
                                   :routes [["/ui" "show-ui" {:name ""}]
                                            ["/ui/{name*}" "show-ui"]
                                            ["/m/ingest" "show-ui" {:name "ingest"}]
                                            ["/m/tickets" "show-ui" {:name "tickets"}]
                                            ["/{page*}" "show-page"]]}]]}
            """
        s.frame = frame
        s.frameTree = try await s.room.ask { try $0.panes(source: frame) }
        await s.settled()
        func marked() -> String? { FrameParts.shownAddress(in: aside, session: s, manager: m) }

        await s.follow("/ui")
        XCTAssertEqual(marked(), "/ui")
        await s.run(["show-ui", .value("tickets")])
        await s.settled()
        XCTAssertEqual(s.address, "/m/tickets", "the screen is shown at its own address")
        XCTAssertEqual(s.followed("route/current").first, "route:tickets")
        XCTAssertEqual(marked(), "/m/tickets", "the sidebar marks Tickets, not UIs")
        XCTAssertEqual(s.backList, ["/ui"])

        await s.goBack()
        XCTAssertEqual(s.address, "/ui")
        XCTAssertEqual(marked(), "/ui", "Back marks what it brings")
        await s.goForward()
        XCTAssertEqual(s.address, "/m/tickets")
        XCTAssertEqual(marked(), "/m/tickets", "and so does Forward")

        await s.run(["show-ui", .value("browse")])
        await s.settled()
        XCTAssertEqual(s.address, "/ui/browse", "a UI with no address of its own is at the one every UI has")
        XCTAssertEqual(marked(), "/ui")
        await s.goBack()
        XCTAssertEqual(marked(), "/m/tickets")

        // a typed or old /ui/tickets: the same screen, marked Tickets, at the address typed
        await s.follow("/ui/tickets")
        await s.settled()
        XCTAssertEqual(s.address, "/ui/tickets", "the address stays as it was typed")
        XCTAssertEqual(s.followed("route/current").first, "route:tickets")
        XCTAssertEqual(marked(), "/m/tickets", "the sidebar marks Tickets: the least surprising route")
        await s.goBack()
        XCTAssertEqual(s.address, "/m/tickets", "history keeps what was typed")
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
        let made = try await s.room.ask { try $0.toolbar(table: table) }
        XCTAssertEqual(s.rows(of: "commands/toolbar"), made)
        XCTAssertEqual(s.toolbarRows, s.rows(of: "commands/toolbar"), "the platform's toolbar is made of these rows")
        XCTAssertFalse(s.toolbarRows.isEmpty)
        XCTAssertEqual(
            s.toolbarCommands.map(\.name), s.rows(of: "commands/toolbar").compactMap { $0.first?.string },
            "in the rows' order: nothing is sorted or grouped again")
        XCTAssertEqual(
            s.toolbarCommands.map(\.toolbar), s.rows(of: "commands/toolbar").map { $0[1].string }, "each in the row's group")
        XCTAssertEqual(s.toolbarGroups.last, "primary", "the frame's own group last")
        XCTAssertEqual(s.toolbarGroups.flatMap { s.toolbarGroup($0) }, s.toolbarCommands)
        XCTAssertEqual(s.barCommands(without: ["primary"]), s.toolbarCommands.filter { $0.toolbar != "primary" })
        let toolbar = try XCTUnwrap(s.tree?.root?.children.first { $0.tag == "toolbar" })
        XCTAssertEqual(toolbar["follows"]?.string, "commands/toolbar")
        XCTAssertEqual(toolbar["rows"]?.string, "toolbar", "a follower drawn from the rows says the kind")
        XCTAssertNil(toolbar["html"], "and has nothing drawn in its place")

        // an application's own component answers the same way
        s.provide(live: "commands") { _, _ in [[.string("mine")]] }
        XCTAssertEqual(s.followed("commands/toolbar"), ["mine"])
        s.provide(live: "commands") { _, _ in [["mine", "tools", "Mine", "Mine: do it", "hammer", false]] }
        XCTAssertEqual(
            s.toolbarCommands, [TableCommand(name: "mine", title: "Mine", toolbar: "tools", symbol: "hammer")],
            "and the platform's toolbar is made of what it says")
    }

    /// Before a frame is drawn no pane provides the toolbar's rows: they are the core's
    /// for the table in force, and once the frame's `:commands` is there, its rows.
    func testTheToolbarIsTheCoresRowsWhereNoPaneProvidesThem() async throws {
        let s = try await routedSession()
        await s.show("live")
        let table = try XCTUnwrap(s.commandTable)
        let asked = try await s.room.ask { try $0.toolbar(table: table) }
        XCTAssertEqual(s.toolbarRows, asked)
        // the document shown has the `:commands`; a session with only a frame's table
        let bare = Session(transport: LocalTransport(core: Core(), documents: [:]), core: Core())
        XCTAssertEqual(bare.toolbarRows, [], "no table: no toolbar")
        bare.frameTree = PaneTree(["table": table, "root": ["tag": "main", "children": []]])
        await bare.settled()
        XCTAssertNil(bare.publisher(of: "commands/toolbar"))
        XCTAssertEqual(bare.toolbarRows, asked, "the core's answer for the table in force")
        XCTAssertEqual(bare.toolbarCommands.map(\.name), asked.compactMap { $0.first?.string })
        // the table in force changes: the rows are asked for again
        bare.frameTree = PaneTree(["table": ["commands": [:]], "root": ["tag": "main", "children": []]])
        await bare.settled()
        XCTAssertEqual(bare.toolbarRows, [])
    }

    /// What a gadget holds is a live source of one row, by the name the gadget provides
    /// its value under: read as any live source is, let go of when its sheet is over —
    /// and not what the application said itself. Each source is observed on its own.
    func testWhatAGadgetHoldsIsALiveSource() async throws {
        let s = try await routedSession()
        XCTAssertNil(s.held("word-field/value"))
        XCTAssertEqual(s.rows(of: "word-field/value"), [])
        s.setLive("word-field/value", "lace")
        s.setLive("form:reply:1/text", "so")
        XCTAssertEqual(s.held("word-field/value"), "lace")
        XCTAssertEqual(s.rows(of: "word-field/value"), [["lace"]], "one row of one value")
        XCTAssertEqual(s.followed("word-field/value"), ["lace"])
        XCTAssertTrue(s.follows("word-field/value", "lace"))
        XCTAssertEqual(s.heldByGadgets, ["word-field/value": "lace", "form:reply:1/text": "so"])

        s.publish("route/current", [["route:graph"]])
        XCTAssertEqual(s.heldByGadgets.count, 2, "what the application says is not a gadget's")

        // a change to one source draws again what reads it, and nothing that reads another
        var drawn: [String] = []
        withObservationTracking {
            _ = s.followed("route/current")
        } onChange: {
            drawn.append("route")
        }
        withObservationTracking {
            _ = s.held("word-field/value")
        } onChange: {
            drawn.append("field")
        }
        withObservationTracking {
            _ = s.held("never/said")
        } onChange: {
            drawn.append("never")
        }
        s.setLive("word-field/value", "engine")
        XCTAssertEqual(drawn, ["field"], "a key typed in a field draws no follower of the router again")
        s.setLive("never/said", "now")
        XCTAssertEqual(drawn, ["field", "never"], "what read a source nothing was said of is drawn when something is")

        // a form's values go when what they are in is drawn again; a sheet's with the sheet
        s.release { $0.hasPrefix("form:") }
        XCTAssertNil(s.held("form:reply:1/text"))
        XCTAssertEqual(s.held("word-field/value"), "engine")
        s.release()
        XCTAssertEqual(s.heldByGadgets, [:])
        XCTAssertEqual(s.rows(of: "word-field/value"), [])
        XCTAssertEqual(s.followed("route/current"), ["route:graph"], "the application's own stays, its to take back")
        s.publish("route/current", nil)
    }
}

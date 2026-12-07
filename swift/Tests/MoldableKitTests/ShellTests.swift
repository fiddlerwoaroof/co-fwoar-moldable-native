import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

#if os(macOS)
import AppKit
#endif

@MainActor
final class ShellTests: XCTestCase {
    /// Regression test for ticket:f7c046bf: once a phone is on its sidebar, neither
    /// scroll-heading geometry updates (`session.reading`), notices, redraws, nor in-page
    /// `#fragment` jumps advance the split view to the page — only a new routed navigation
    /// (`session.navigation`), including re-picking the page already shown.
    func testShellNavigationGateAdvancesOnlyOnNewNavigation() async throws {
        let s = try await routedSession()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/{page*}" "show-page"]]}]}
            """
        s.handle("show-page") { _, _ in true }

        await s.follow("/alpha")
        var gate = ShellNavigationGate(initialNavigation: s.navigation)
        XCTAssertTrue(gate.shouldShowDetailOnMount(startsOnDetail: true, currentNavigation: s.navigation))
        XCTAssertFalse(gate.shouldShowDetailOnMount(startsOnDetail: true, currentNavigation: s.navigation))

        s.heading("intro", isAt: -18)
        XCTAssertEqual(s.reading, "intro")
        XCTAssertFalse(gate.shouldAdvanceToDetail(for: s.navigation), "reading heading change must not advance")

        s.say("Copied 4 UIs to read offline.")
        XCTAssertFalse(gate.shouldAdvanceToDetail(for: s.navigation), "a notice must not advance")

        await s.redraw()
        XCTAssertFalse(gate.shouldAdvanceToDetail(for: s.navigation), "a redraw must not advance")

        await s.follow("#intro")
        XCTAssertFalse(gate.shouldAdvanceToDetail(for: s.navigation), "an in-page fragment must not advance")

        await s.follow("/alpha")
        XCTAssertTrue(gate.shouldAdvanceToDetail(for: s.navigation), "re-picking the current page advances once")
        XCTAssertFalse(gate.shouldAdvanceToDetail(for: s.navigation), "subsequent layout passes stay quiet")
    }

    func testUnopenedBrowserStartsOnSidebarUntilPicked() {
        var gate = ShellNavigationGate(initialNavigation: 0)
        XCTAssertFalse(gate.shouldShowDetailOnMount(startsOnDetail: false, currentNavigation: 0))
        XCTAssertFalse(gate.shouldAdvanceToDetail(for: 0))
        XCTAssertTrue(gate.shouldAdvanceToDetail(for: 1))
        XCTAssertFalse(gate.shouldAdvanceToDetail(for: 1))
    }

    func testExtractedSidebarTurnsTitleSearchLinksAndDrawersIntoNativeChrome() async throws {
        let s = try await routedSession()
        let m = FrameManager.standard()
        m.registerSidebarTitle("brand") { $0["title"]?.string }
        m.registerSidebarSearch("find") { p in
            SidebarSearch(placeholder: p["placeholder"]?.string ?? "Search") { _, _ in [] }
        }
        m.registerSidebar("drawers") { pane in
            (pane["sections"]?.array ?? []).map { sec in
                SidebarSection(
                    title: sec["title"]?.string ?? "",
                    items: (sec["items"]?.array ?? []).map { item in
                        SidebarItem(
                            title: AttributedString(item["title"]?.string ?? ""),
                            address: item["href"]?.string ?? ""
                        )
                    }
                )
            }
        }
        let aside: JSON = [
            "tag": "sidebar",
            "children": [
                ["tag": "brand", "title": "Docs"],
                ["tag": "find", "placeholder": "Filter…"],
                ["tag": "links", "props": ["items": [["Index", "/index"], ["UIs", "/ui"], ["In", "/m/ingest"], ["Graph", "/graph"]]]],
                [
                    "tag": "drawers",
                    "sections": [
                        [
                            "title": "Concepts",
                            "items": [
                                ["title": "Alpha", "href": "/alpha"],
                                ["title": "Beta", "href": "/beta"],
                            ],
                        ]
                    ],
                ],
            ],
        ]
        let extracted = ExtractedSidebar.extract(from: aside, manager: m)
        XCTAssertEqual(extracted.title, "Docs")
        XCTAssertEqual(extracted.search?.placeholder, "Filter…")
        XCTAssertEqual(extracted.blocks.count, 2, "untitled top links section + Concepts drawer, zero fallback panes")

        s.address = "/"
        XCTAssertEqual(FrameParts.shownAddress(in: aside, session: s, manager: m), "/index", "root matches /index")
        s.address = "/beta#notes"
        XCTAssertEqual(FrameParts.shownAddress(in: aside, session: s, manager: m), "/beta")
        s.address = "/graph?q=%5B%3Afind+%3Fe%5D"
        XCTAssertEqual(FrameParts.shownAddress(in: aside, session: s, manager: m), "/graph", "top link matches across URL query")
        s.address = "/ui/tickets?ticket=12f99dd3"
        XCTAssertEqual(FrameParts.shownAddress(in: aside, session: s, manager: m), "/ui", "child UI matches /ui prefix")
        s.address = "/m/ingest"
        XCTAssertEqual(FrameParts.shownAddress(in: aside, session: s, manager: m), "/m/ingest")
        s.address = "/unlisted"
        XCTAssertNil(FrameParts.shownAddress(in: aside, session: s, manager: m))

        let linksPane: JSON = [
            "tag": "links",
            "follows": "route/current",
            "props": ["items": [["Index", "/index"], ["UIs", "/ui"], ["Graph", "/graph"]]],
        ]
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, address: "/graph?q=x"), "/graph")
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, address: "/ui/browse#sec"), "/ui")
        XCTAssertEqual(LinksPane.activeAddress(in: linksPane, address: "/"), "/index")
    }

    #if os(macOS)
    func testMacHIGToolbarTrackingSeparatorSubtitleAndPinnedSearch() async throws {
        let s = try await routedSession()
        let m = FrameManager.standard()
        let blocks: [SidebarBlock] = [
            .sections([
                SidebarSection(
                    title: "",
                    items: [SidebarItem(title: AttributedString("Index"), systemImage: "books.vertical", address: "/index")]
                ),
                SidebarSection(
                    title: "Concepts",
                    items: [SidebarItem(title: AttributedString("Beta"), address: "/beta")]
                ),
            ])
        ]
        let search = SidebarSearch(placeholder: "Filter…") { _, _ in
            [SidebarSearchHit(title: "Alpha", subtitle: "Intro", address: "/alpha")]
        }
        let config = ShellConfiguration(
            session: s,
            manager: m,
            title: "Beta",
            subtitle: "wiki/beta.md",
            sidebarTitle: "Wiki",
            sidebarSearch: search,
            sidebar: blocks,
            shown: "/beta",
            navigation: 1,
            startsOnDetail: true,
            side: ["tag": "text", "text": ["Contents"]],
            pick: { _ in },
            bar: { _ in
                [
                    .button(id: "back", title: "Back", systemImage: "chevron.backward", placement: .navigation) {},
                    .button(id: "ask", title: "Ask", systemImage: "questionmark.bubble", key: BarShortcut("k")) {},
                ]
            },
            detail: AnyView(Text("Body"))
        )
        let controller = MacSplitController()
        controller.apply(config)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        window.contentView?.layoutSubtreeIfNeeded()
        await Task.yield()
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(window.title, "Beta")
        XCTAssertEqual(window.subtitle, "wiki/beta.md")
        let toolbarItems = try XCTUnwrap(window.toolbar?.items)
        XCTAssertTrue(toolbarItems.contains { $0 is NSTrackingSeparatorToolbarItem }, "tracks sidebar divider")
        let backItem = try XCTUnwrap(toolbarItems.first { $0.itemIdentifier.rawValue == "back" })
        XCTAssertTrue(backItem.isNavigational, "navigation buttons sit to the left of the window title")

        let layoutTop = window.contentLayoutRect.maxY
        let detailView = controller.detailColumn.host.view
        XCTAssertLessThanOrEqual(detailView.convert(detailView.bounds, to: nil).maxY, layoutTop + 1)
        let inspectorView = controller.inspectorColumn.host.view
        XCTAssertLessThanOrEqual(inspectorView.convert(inspectorView.bounds, to: nil).maxY, layoutTop + 1)

        let searchField = controller.sidebarController.searchField
        XCTAssertFalse(searchField.isHidden)
        let searchInWindow = searchField.convert(searchField.bounds, to: nil)
        XCTAssertLessThanOrEqual(searchInWindow.maxY, layoutTop + 1, "search field sits below traffic lights")
        let scrollInWindow = controller.sidebarController.scrollView.convert(
            controller.sidebarController.scrollView.bounds,
            to: nil
        )
        XCTAssertLessThanOrEqual(scrollInWindow.maxY, searchInWindow.minY + 1, "outline scrolls cleanly below search field")
    }
    #endif

    func testMoldableBrowserAddsChangeServerItemOnlyWhenProvided() async throws {
        let s = try await routedSession()
        await s.show("own")
        let withoutAction = MoldableBrowser(session: s)
        XCTAssertFalse(withoutAction.barItems().contains { $0.id == "moldable.server" })

        let withAction = MoldableBrowser(session: s) {}
        XCTAssertTrue(withAction.barItems().contains { $0.id == "moldable.server" })
        XCTAssertEqual(s.name, "own")
    }
}

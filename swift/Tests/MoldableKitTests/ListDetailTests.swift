import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// A list-detail as the platform lays it out (facts#4759ddd1, facts#45b75575): columns
/// where there is room; where there is not (an iPhone), the collection alone, what is
/// chosen pushed as the next level, and Back putting it away again through the loop — the
/// level following the state, and the state the address.
@MainActor
final class ListDetailTests: XCTestCase {
    private static let picks = """
        {:ui/title "Picks"
         :ui/state {:who nil}
         :ui/slots {:who {:type :person}}
         :ui/sources {:people {:query [:find ?p ?b :where [?p :person/born ?b]]}}
         :ui/commands {:pick {:doc "Read about them" :args [[:who :person]] :do [[:set :who :who]]}}
         :ui/translators [{:from :person :gesture :select :command [:pick :object]}]
         :ui/layout [:list-detail
                     [:table {:source :people :title "Born"}]
                     [:inspector {:slot :who :empty "Click someone to read about them."}]]}
        """

    private func session() async throws -> Session {
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        docs["picks"] = ("Picks", Self.picks)
        let s = Session(transport: LocalTransport(core: try Fixtures.core(), documents: docs), core: try Fixtures.core())
        await s.refreshListing()
        await s.show("own")
        s.frame = """
            {:ui/title "Frame" :ui/layout [:router {:routes [["/ui/{name}" "show-ui"] ["/{page*}" "show-page"]]}]}
            """
        s.handle("show-page") { _, _ in true }
        s.handle("show-ui") { s, arg in
            if let name = arg?.text { await s.show(name, state: s.queryState) }
            return true
        }
        return s
    }

    private func listDetail(_ s: Session) throws -> ListDetailLayout {
        func find(_ p: JSON) -> JSON? { p.tag == "list-detail" ? p : p.children.lazy.compactMap(find).first }
        return ListDetailLayout(pane: try XCTUnwrap(s.tree?.root.flatMap(find), "the list-detail is drawn"))
    }

    private let ada: JSON = ["eid": 3, "type": "person", "title": "Ada Lovelace", "object": "ada", "ns": "person"]

    /// On an iPhone (compact width) only the collection is drawn; choosing an item is the
    /// document's state, at its address, and the detail is then a level to push, titled with
    /// the item. Back runs the detail's close: the slot is empty, the address the list's, the
    /// collection as it was — and choosing the same item again pushes again.
    func testInCompactWidthChoosingPushesAndBackKeepsTheList() async throws {
        let s = try await session()
        await s.follow("/ui/picks")
        XCTAssertEqual(s.name, "picks")
        var layout = try listDetail(s)
        XCTAssertEqual(
            ListDetailLayout.arrangement(compactWidth: true, width: 390, least: 256, spacing: 20, canPush: true), .push,
            "an iPhone: the next level")
        XCTAssertNil(layout.level, "nothing chosen, nothing pushed")
        XCTAssertEqual(DetailLevelStep.next(shown: false, wanted: layout.level, appeared: true), .none)
        let list = layout.collection

        await s.gesture("select", on: ada)
        XCTAssertEqual(s.state["who"], "ada", "choosing is the document's state")
        XCTAssertEqual(s.address, "/ui/picks?who=ada", "and in the address")
        layout = try listDetail(s)
        let level = try XCTUnwrap(layout.level, "something chosen: a level")
        XCTAssertEqual(level.title, "Ada Lovelace", "titled with the item")
        XCTAssertEqual(level.panes.first?.tag, "inspector", "the detail is what is pushed")
        XCTAssertEqual(DetailLevelStep.next(shown: false, wanted: level, appeared: true), .push(animated: true))
        XCTAssertEqual(DetailLevelStep.next(shown: true, wanted: level, appeared: true), .update, "drawn again: the same level")
        // the list under it is as it was, but for the row of what is chosen, marked
        func unmarked(_ p: JSON?) -> JSON? {
            guard case .object(var o)? = p else { return p }
            o["chosen"] = nil
            return .object(o)
        }
        XCTAssertEqual(unmarked(layout.collection), unmarked(list), "the list under it is as it was")
        XCTAssertEqual(layout.collection?["chosen"], [0], "but for the row of what is chosen")

        // Back: a step back in the history, to the list's address and its state
        XCTAssertEqual(DetailLevelStep.goingBack(from: level).map(\.activation), [["clear-slot", "who"]])
        XCTAssertTrue(DetailLevelStep.backIsHistory(address: s.address, back: s.backList))
        await DetailLevelStep.wentBack(from: level, in: PaneContext(session: s, manager: .standard()))
        XCTAssertEqual(s.address, "/ui/picks", "the address the list's")
        XCTAssertEqual(s.forwardList.last, "/ui/picks?who=ada", "gone back, not written anew")
        XCTAssertEqual(s.state["who"] ?? .null, .null, "the slot is empty again")
        layout = try listDetail(s)
        XCTAssertNil(layout.level)
        XCTAssertEqual(layout.collection, list, "and the list is kept")
        XCTAssertEqual(DetailLevelStep.next(shown: true, wanted: nil, appeared: true), .pop, "emptied otherwise, the level goes")

        await s.gesture("select", on: ada)
        XCTAssertNotNil(try listDetail(s).level, "the same item chosen again pushes again")
    }

    /// An address that carries the choice (a deep link, the state brought back) has the
    /// level there as the screen is first shown, pushed without a transition.
    func testAnAddressThatNamesTheChoiceHasTheLevel() async throws {
        let s = try await session()
        await s.follow("/ui/picks?who=ada")
        XCTAssertEqual(s.state["who"], "ada")
        let level = try XCTUnwrap(try listDetail(s).level)
        XCTAssertEqual(DetailLevelStep.next(shown: false, wanted: level, appeared: false), .push(animated: false))

        // Back from it: no step of this UI's to go back to, so its close is run
        XCTAssertFalse(DetailLevelStep.backIsHistory(address: s.address, back: s.backList))
        await DetailLevelStep.wentBack(from: level, in: PaneContext(session: s, manager: .standard()))
        XCTAssertEqual(s.name, "picks", "still the list")
        XCTAssertEqual(s.state["who"] ?? .null, .null, "the slot is empty")
        XCTAssertEqual(s.address, "/ui/picks", "and the address the list's")
        XCTAssertNil(try listDetail(s).level)
    }

    /// The collection says which of its rows holds what the detail shows (the core's
    /// `"chosen"`; ticket 2d176c9e): none while nothing is chosen, that one once it is.
    /// On the Mac it is the table's selection, given without running anything; a row
    /// the reader selects is its object selected.
    func testTheCollectionMarksWhatIsChosen() async throws {
        let s = try await session()
        await s.follow("/ui/picks")
        func table() throws -> JSON { try XCTUnwrap(try listDetail(s).collection) }
        XCTAssertEqual(TableOrder.chosen(try table()), [], "a choice to hold, nothing chosen")
        await s.gesture("select", on: ada)
        let chosen = try XCTUnwrap(TableOrder.chosen(try table()))
        XCTAssertEqual(chosen.map { $0.array?.first?["object"] }, ["ada"], "the row of what is chosen")
        XCTAssertNil(TableOrder.chosen(["tag": "table", "rows": []]), "a table with no choice to hold")
        #if os(macOS)
        let rows = try XCTUnwrap(try table()["rows"]?.array)
        let ctx = PaneContext(session: s, manager: .standard())
        let coordinator = MacTable.Coordinator()
        let view = OpenTable()
        view.dataSource = coordinator
        view.delegate = coordinator
        coordinator.table = view
        coordinator.update(columns: ["p", "b"], rows: rows, order: nil, chosen: chosen, ctx: ctx)
        let at = try XCTUnwrap(rows.firstIndex { chosen.contains($0) })
        XCTAssertEqual(view.selectedRowIndexes, IndexSet(integer: at), "what is chosen is the selection")
        XCTAssertEqual(s.state["who"], "ada", "and nothing was run for it")
        // a row the reader selects: its object selected, through the loop
        let other = try XCTUnwrap(rows.indices.first { $0 != at })
        let object = try XCTUnwrap(rows[other].array?.first?["object"]?.string)
        view.selectRowIndexes(IndexSet(integer: other), byExtendingSelection: false)
        for _ in 0..<50 where s.state["who"]?.string != object { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(s.state["who"]?.string, object, "the row selected is what is chosen")
        #endif
    }

    /// Back is a step in the history only to this UI's own address before the item.
    func testBackIsAStepInTheHistoryOnlyWithinTheUI() {
        XCTAssertTrue(DetailLevelStep.backIsHistory(address: "/m/tickets?ticket=t1", back: ["/", "/m/tickets"]))
        XCTAssertTrue(DetailLevelStep.backIsHistory(address: "/m/tickets?ticket=t2", back: ["/m/tickets?ticket=t1"]))
        XCTAssertFalse(DetailLevelStep.backIsHistory(address: "/m/tickets?ticket=t1", back: ["/example-concept"]))
        XCTAssertFalse(DetailLevelStep.backIsHistory(address: "/m/tickets?ticket=t1", back: []))
        XCTAssertFalse(DetailLevelStep.backIsHistory(address: nil, back: ["/m/tickets"]))
    }

    /// Where there is room — an iPad in regular width, the Mac — the list and its detail are
    /// columns; a list-detail too narrow for two on an iPad is the next level, and on the Mac
    /// (no navigation stack to push onto) its parts one under another.
    func testInRegularWidthTheyAreColumns() {
        let least: CGFloat = 256
        XCTAssertEqual(
            ListDetailLayout.arrangement(compactWidth: false, width: 900, least: least, spacing: 20, canPush: true), .columns)
        XCTAssertEqual(
            ListDetailLayout.arrangement(compactWidth: false, width: nil, least: least, spacing: 20, canPush: true), .columns,
            "before its width is known: as the size class says")
        XCTAssertEqual(
            ListDetailLayout.arrangement(compactWidth: false, width: 400, least: least, spacing: 20, canPush: true), .push,
            "a list-detail nested in a narrow column")
        XCTAssertEqual(
            ListDetailLayout.arrangement(compactWidth: true, width: 390, least: least, spacing: 20, canPush: false), .stacked,
            "nothing to push onto")
        XCTAssertEqual(
            ListDetailLayout.arrangement(compactWidth: false, width: 900, least: least, spacing: 20, canPush: false), .columns,
            "the Mac's split, where each column has its least")
        XCTAssertEqual(
            ListDetailLayout.arrangement(compactWidth: false, width: 600, least: least, spacing: 20, canPush: false, parts: 3),
            .stacked, "three columns need room for three")
        XCTAssertEqual(
            ListDetailLayout.arrangement(compactWidth: false, width: nil, least: least, spacing: 20, canPush: false), .columns,
            "before its width is known")
    }

    /// A list-detail nested in a detail is a level of its own: the outer one's level is
    /// what its own inspectors hold, and it puts away only those.
    func testANestedListDetailIsALevelOfItsOwn() {
        let inner: JSON = [
            "tag": "list-detail", "kind": "container",
            "children": [
                ["tag": "table", "kind": "view"],
                ["tag": "inspector", "slot": "b", "inspecting": ["ref": "b1"], "close": ["activate": ["clear-slot", "b"]]],
            ],
        ]
        let outer = ListDetailLayout(pane: [
            "tag": "list-detail", "kind": "container",
            "children": [
                ["tag": "table", "kind": "view"],
                [
                    "tag": "stack",
                    "children": [
                        [
                            "tag": "inspector", "slot": "a",
                            "inspecting": ["ref": "a1", "object": ["object": "a1", "type": "thing", "title": "A one"]],
                            "close": ["activate": ["clear-slot", "a"]],
                        ],
                        inner,
                    ],
                ],
            ],
        ])
        let level = outer.level
        XCTAssertEqual(level?.title, "A one")
        XCTAssertEqual(level?.closes.map { Gadget($0).activation }, [["clear-slot", "a"]])
        XCTAssertEqual(ListDetailLayout(pane: inner).level?.closes.map { Gadget($0).activation }, [["clear-slot", "b"]])
    }
}

/// The Mac's split (ticket 3ec6ecec): the collection two parts of the width and each column
/// of the detail three, as the row it replaces gave them; a divider dragged moves width
/// between the two columns beside it, and neither goes below its least.
final class SplitSharesTests: XCTestCase {
    func testADividerMovesWidthBetweenItsNeighboursAndNoFurther() {
        XCTAssertEqual(SplitShares.initial(2), [0.4, 0.6])
        XCTAssertEqual(SplitShares.widths(shares: [0.4, 0.6], total: 1000), [400, 600])
        let moved = SplitShares.moved([0.4, 0.6], divider: 0, by: 100, room: 1000, least: 256)
        XCTAssertEqual(moved[0], 0.5, accuracy: 1e-9)
        XCTAssertEqual(moved[1], 0.5, accuracy: 1e-9)
        let far = SplitShares.moved([0.4, 0.6], divider: 0, by: 900, room: 1000, least: 256)
        XCTAssertEqual(far[1], 0.256, accuracy: 1e-9, "the detail keeps its least")
        let back = SplitShares.moved([0.4, 0.6], divider: 0, by: -900, room: 1000, least: 256)
        XCTAssertEqual(back[0], 0.256, accuracy: 1e-9, "and so does the collection")
        let three = SplitShares.moved(SplitShares.initial(3), divider: 1, by: 50, room: 1000, least: 100)
        XCTAssertEqual(three[0], SplitShares.initial(3)[0], "a divider moves only its neighbours")
        XCTAssertEqual(three.reduce(0, +), 1, accuracy: 1e-9)
    }
}

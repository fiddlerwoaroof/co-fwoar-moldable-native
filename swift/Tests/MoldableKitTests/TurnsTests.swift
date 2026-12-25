import AppKit
import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// Gestures and commands sent to the core and answered: in the order they were made, an
/// answer about what is no longer shown dropped, and what is typed meanwhile kept.
@MainActor
final class TurnsTests: XCTestCase {
    func session() async throws -> Session {
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let s = Session(transport: LocalTransport(core: try Fixtures.core(), documents: docs), core: try Fixtures.core())
        await s.refreshListing()
        await s.show("own")
        await s.settled()
        return s
    }

    /// The core kept busy until what is returned is called: whatever is asked waits.
    func busy(_ s: Session) async -> () -> Void {
        let go = DispatchSemaphore(value: 0)
        let (begun, begin) = AsyncStream.makeStream(of: Void.self)
        let room = s.room
        Task.detached {
            _ = try? await room.ask { _ in
                begin.finish()
                go.wait()
            }
        }
        for await _ in begun {}
        return { go.signal() }
    }

    /// Let what was begun on the main actor go as far as it can without the core.
    func letGo() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func testTwoQuickTapsAreTwoCommandsInOrderTheSecondOverWhatTheFirstLeft() async throws {
        let s = try await session()
        let go = await busy(s)
        let taps = [
            Task { await s.run(["set-slot", "word", "=one"]) }, Task { await s.run(["set-slot", "where", "london"]) },
            Task { await s.run(["set-slot", "word", "=two"]) },
        ]
        await letGo()
        XCTAssertEqual(s.state["word"], .null, "nothing is answered yet, and nobody waited for it")
        go()
        for tap in taps { await tap.value }
        XCTAssertEqual(s.state["word"], "=two")
        XCTAssertEqual(s.state["where"], "london", "what each left is there for the next")
    }

    /// A command that wants an object, and a tap on one before the core has said so: the
    /// tap answers it.
    func testATapAfterACommandThatWantsAnObjectAnswersIt() async throws {
        let s = try await session()
        await s.run(["clear-slot", "who"])
        let grace: JSON = ["type": "person", "object": "grace", "value": false, "title": "Grace"]
        let go = await busy(s)
        let (pick, tap) = (Task { await s.run(["pick"]) }, Task { await s.gesture("select", on: grace) })
        await letGo()
        go()
        await pick.value
        await tap.value
        XCTAssertNil(s.wanted)
        XCTAssertEqual(s.state["who"], "grace")
    }

    func testAnAnswerAboutADrawingSinceReplacedIsDropped() async throws {
        let s = try await session()
        let go = await busy(s)
        let tap = Task { await s.run(["set-slot", "word", "=late"]) }
        await letGo()
        // another screen is shown while the core is asked
        let made = PaneTree(["title": "Made", "root": ["tag": "made", "kind": "control"], "table": s.tree?.table ?? [:]])
        s.displayed = .custom(DisplayedScreen.Custom(tree: made, model: nil, offline: false))
        go()
        await tap.value
        await s.settled()
        XCTAssertEqual(s.tree?.title, "Made", "it is not drawn again over it")
        XCTAssertEqual(s.state, [:])
        // a drawing asked for and then overtaken is never shown
        let again = await busy(s)
        let (first, second) = (Task { await s.show("own") }, Task { await s.present(made) })
        await letGo()
        again()
        await first.value
        await second.value
        XCTAssertEqual(s.tree?.title, "Made")
    }

    func testWhatIsTypedMeanwhileIsKept() async throws {
        let s = try await session()
        // a value edited in place is given, and more typed before the core answers
        s.setLive("held/value", "engine")
        var go = await busy(s)
        let given = Task { await s.commit(live: "held/value") }
        await letGo()
        s.setLive("held/value", "engines")
        go()
        await given.value
        XCTAssertEqual(s.state["word"], "=engine")
        XCTAssertEqual(s.held("held/value"), "engines")
        // a view's fields are cleared when its command is done — not of what was typed since
        s.setLive("a/value", "sent")
        s.setLive("b/value", "sent")
        let typed = s.heldByGadgets
        s.setLive("b/value", "since")
        s.clear(Clearing(said: ["clear": ["a/value", "b/value"]], given: [:], typed: typed))
        XCTAssertEqual(s.held("a/value"), "")
        XCTAssertEqual(s.held("b/value"), "since")
        // only a box text is typed in is emptied: a choice has no empty option — shown
        // afresh a menu holds what it was drawn holding, done it keeps what was chosen
        let menu: JSON = ["class": "option-pane", "live": "m/value", "value": "haiku", "options": [["value": "haiku", "text": "Haiku"]]]
        let box: JSON = ["class": "text-field", "live": "t/value", "value": ""]
        let drawn = Session.gadgets(in: [
            ["tag": "stack", "children": [["tag": "menu", "gadget": menu], ["tag": "field", "gadget": box]]]
        ])
        XCTAssertEqual(drawn, ["m/value": menu, "t/value": box], "the gadgets drawn, by the name each holds its value under")
        for outcome in ["shown", "done"] {
            s.setLive("m/value", "opus")
            s.setLive("t/value", "typed")
            s.clear(
                Clearing(said: ["clear": ["m/value", "t/value"]], given: [:], typed: s.heldByGadgets, outcome: outcome, gadgets: drawn))
            XCTAssertEqual(s.held("t/value"), "", outcome)
            XCTAssertEqual(s.held("m/value"), outcome == "shown" ? nil : "opus", outcome)
        }
        // a sheet made again from what its fields hold keeps what is typed while it is
        await s.run(["note"])
        let reads = try XCTUnwrap(s.asking?.reads)
        let word = reads["word"] ?? "word"
        s.setLive(word, "lace")
        go = await busy(s)
        let following = Task { await s.followSheet() }
        await letGo()
        s.setLive(word, "laces")
        go()
        await following.value
        XCTAssertEqual(s.held(s.asking?.reads["word"] ?? "word"), "laces")
        // and one cancelled meanwhile does not come back
        go = await busy(s)
        let late = Task { await s.followSheet() }
        await letGo()
        s.cancelSheet()
        go()
        await late.value
        XCTAssertNil(s.asking)
    }

    /// A grid's rows are written by the core: the button pressed right after the last
    /// letter sends them as they are then.
    func testAGridIsWrittenBeforeWhatReadsIt() async throws {
        let s = try await session()
        let go = await busy(s)
        s.setLive("rows/value", columns: ["word"], rows: [["moth"]])
        var read: String?
        s.whenWritten { read = s.held("rows/value") }
        XCTAssertNil(read)
        go()
        await s.written()
        await letGo()
        XCTAssertEqual(read, #"[["moth"]]"#)
        s.whenWritten { read = "now" }
        XCTAssertEqual(read, "now", "with none on its way, nothing waits")
    }

    /// Nothing is asked of a drag until one begins: drawing a presentation is not one.
    func testDrawingAPresentationBeginsNoDrag() async throws {
        let s = try await session()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ScrollView { MoldableContent(session: s) })
        window.layoutIfNeeded()
        window.displayIfNeeded()
        await letGo()
        window.close()
        XCTAssertNil(s.drag)
    }

    /// What takes what is dragged is asked once, as the drag begins.
    func testADragsTargetsAreAskedForAsItBegins() async throws {
        let s = try await session()
        var table = try XCTUnwrap(s.tree?.table.object)
        table["translators"] = .array(
            (table["translators"]?.array ?? []) + [
                [
                    "id": 99, "from": "place", "onto": "person", "to": "command", "gesture": "drop", "priority": 0,
                    "doc": "Pick", "command": ["pick", "target"],
                ]
            ])
        s.frameTree = PaneTree(["table": .object(table), "root": ["tag": "main", "children": []]])
        s.displayed = .document(
            DisplayedScreen.Document(
                name: "own", state: s.state, tree: PaneTree(["table": .object(table), "root": s.tree?.root ?? .null]), offline: false))
        await s.settled()
        let person = try XCTUnwrap(s.can.answers.first { $0.value.drops && $0.key["object"] == "grace" }?.key)
        let place: JSON = ["type": "place", "object": "london", "value": false, "title": "London"]
        XCTAssertNil(s.drag)
        let go = await busy(s)
        s.dragBegan(place)
        XCTAssertTrue(s.takes(place, onto: person), "not answered yet: taken, and the drop does what the core says")
        go()
        await s.dragging?.value
        XCTAssertTrue(s.takes(place, onto: person))
        XCTAssertFalse(s.takes(place, onto: place))
        let asked = s.dragging
        s.dragBegan(place)
        XCTAssertEqual(s.dragging, asked, "asked once")
        s.dragBegan(person)
        await s.dragging?.value
        XCTAssertFalse(s.takes(person, onto: person), "a person is not dropped on one")
        let done = await s.drop(place, onto: person)
        XCTAssertTrue(done)
        XCTAssertEqual(s.state["who"], "grace")
    }
}

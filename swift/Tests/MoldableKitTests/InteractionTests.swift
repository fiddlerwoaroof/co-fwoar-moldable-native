import Observation
import XCTest

@testable import MoldableCore

/// What a view needs of the core as it is drawn, worked out before what it is about is
/// shown and published with it (`Session.can`).
@MainActor
final class InteractionTests: XCTestCase {
    func session() async throws -> Session {
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let s = Session(transport: LocalTransport(core: try Fixtures.core(), documents: docs), core: try Fixtures.core())
        await s.refreshListing()
        return s
    }

    /// When a tree is shown, what a gesture on each of its presentations runs is there:
    /// nothing is drawn once without it and then again.
    func testATreeIsShownWithWhatCanBeDoneInIt() async throws {
        let s = try await session()
        var asShown: (presentations: Int, missing: Int)?
        withObservationTracking {
            _ = s.displayed
        } onChange: {
            // (called as the new tree is about to be set, in the turn that sets it)
            MainActor.assumeIsolated {
                asShown = (s.can.made.found.presentations.count, s.can.made.found.presentations.filter { s.can.answers[$0] == nil }.count)
            }
        }
        await s.show("own")
        XCTAssertGreaterThan(asShown?.presentations ?? 0, 0)
        XCTAssertEqual(asShown?.missing, 0)
        let tree = try XCTUnwrap(s.tree)
        let found = Interaction.Asked.inside([try XCTUnwrap(tree.root)], state: s.state, foresight: nil)
        for p in found.presentations { _ = s.answer(for: p) }
        for c in found.commands { _ = s.enabled(command: c) }
        XCTAssertEqual(s.wished, Interaction.Asked(), "nothing drawn has to be asked for")
        // and it is what the core says of each, asked one at a time
        // (once the server has said which tested translators apply: it is asked after the tree is shown)
        await s.answering?.value
        await s.settled()
        let (table, tested) = (try XCTUnwrap(s.commandTable), s.applying)
        for p in found.presentations {
            let alone = try await s.room.ask {
                (
                    try $0.gesture(table: table, tested: tested, on: p, "select"),
                    try $0.menu(table: table, tested: tested, on: p, words: Session.platformWords)
                )
            }
            XCTAssertEqual(s.answer(for: p).select, alone.0)
            XCTAssertEqual(s.answer(for: p).menu, alone.1)
        }
    }

    /// What nothing foresaw (a link in a pane of HTML) is asked about as it is drawn, and
    /// what reads it is drawn again by the answer.
    func testWhatWasNotForeseenIsAskedAndDrawnAgain() async throws {
        let s = try await session()
        await s.show("own")
        let known = try XCTUnwrap(s.can.made.found.presentations.first { s.can.answers[$0]?.menu.isEmpty == false })
        guard case .object(var o) = known else { return XCTFail("no object") }
        o["title"] = "by another name"
        let other = JSON.object(o)
        var again = false
        withObservationTracking {
            XCTAssertEqual(s.answer(for: other), .nothing)
        } onChange: {
            MainActor.assumeIsolated { again = true }
        }
        await s.settled()
        XCTAssertTrue(again)
        XCTAssertFalse(s.answer(for: other).menu.isEmpty)
    }
}

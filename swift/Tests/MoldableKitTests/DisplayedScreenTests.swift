import Observation
import XCTest

@testable import MoldableCore

@MainActor
final class DisplayedScreenTests: XCTestCase {
    private func flakySession(syncCopy: Bool = false) async throws -> (Flaky, Session, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-displayed-\(UUID().uuidString)")
        let inputs = try Fixtures.inputs
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        let server = Flaky(
            LocalTransport(
                core: try Fixtures.core(), documents: docs,
                snapshot: try XCTUnwrap(inputs["snapshot"]).serialized,
                library: (inputs["library"]?.object ?? [:]).compactMapValues(\.string)))
        let session = Session(transport: server, core: Core(), cache: OfflineCache(directory: dir))
        if syncCopy { _ = await session.sync() }
        return (server, session, dir)
    }

    func testScrollingAndPointingDoNotInvalidateDisplayedOrTree() async throws {
        let (_, session, dir) = try await flakySession()
        defer { try? FileManager.default.removeItem(at: dir) }

        await session.show("own")

        final class Flag: @unchecked Sendable { var fired = false }
        let treeInvalidated = Flag()
        withObservationTracking {
            _ = session.tree
            _ = session.displayed
        } onChange: {
            treeInvalidated.fired = true
        }

        let scrollInvalidated = Flag()
        withObservationTracking {
            _ = session.reading
            _ = session.fragment
        } onChange: {
            scrollInvalidated.fired = true
        }

        session.heading("sec-1", isAt: 10)
        session.point(at: "sec-1")

        XCTAssertFalse(treeInvalidated.fired, "heading/point updates must not invalidate displayed or tree")
        XCTAssertTrue(scrollInvalidated.fired, "reading/fragment observers must still be notified")
        XCTAssertEqual(session.reading, "sec-1")
        XCTAssertEqual(session.fragment, "sec-1")
    }

    func testCustomScreenModelAndTreeSurvivePendingAndFailedShow() async throws {
        final class CustomModel {}

        let (server, session, dir) = try await flakySession()
        defer { try? FileManager.default.removeItem(at: dir) }

        let made = PaneTree(["title": "Ask", "root": ["tag": "made", "kind": "control"]])
        let box = CustomModel()
        await session.present(made, model: box)

        server.down = true
        await session.show("own")
        XCTAssertTrue(session.customModel(as: CustomModel.self) === box, "failed show preserves custom model")
        XCTAssertEqual(session.tree, made, "failed show preserves custom tree")
        XCTAssertNotNil(session.notice)
        let retry = try XCTUnwrap(session.retry)

        server.down = false
        await retry()
        XCTAssertEqual(session.name, "own", "retry retries show(name, state:) cleanly")
        XCTAssertNil(session.customModel(as: CustomModel.self))
        XCTAssertNotNil(session.tree)
    }

    func testCustomScreenPreservesOfflineFromListingFailureAndClearsWhenOnline() async throws {
        let (server, session, dir) = try await flakySession(syncCopy: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        server.down = true
        await session.refreshListing()
        XCTAssertTrue(session.offline, "empty session notes offline after failed listing")

        let gallery = PaneTree(["title": "UIs", "root": ["tag": "ui-gallery", "kind": "control"]])
        await session.present(gallery)
        XCTAssertTrue(session.offline, "gallery presented while offline stays offline")

        server.down = false
        await session.refreshListing()
        XCTAssertFalse(session.offline, "successful online listing clears offline on custom screen")

        server.down = true
        await session.refreshListing()
        XCTAssertTrue(session.offline, "offline listing while custom screen is open marks it offline")
    }
}

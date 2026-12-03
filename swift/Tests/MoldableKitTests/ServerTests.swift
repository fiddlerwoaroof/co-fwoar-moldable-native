import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// Against a running server, where $MOLDABLE_SERVER names one (skipped otherwise):
/// every UI it lists is drawn from the pane tree it serves, and every native pane
/// in them has a concrete view here.
@MainActor
final class ServerTests: XCTestCase {
    func testEveryUIAServerOffersIsDrawn() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOLDABLE_SERVER"], let base = URL(string: address) else {
            throw XCTSkip("set MOLDABLE_SERVER to a moldable server's address")
        }
        let session = Session(
            transport: HTTPTransport(base: base, token: ProcessInfo.processInfo.environment["MOLDABLE_TOKEN"]),
            core: try Core())
        await session.refreshListing()
        XCTAssertFalse(session.uis.isEmpty, session.notice ?? "no UIs")
        let manager = FrameManager.standard()
        var islands: [String: Int] = [:], native = 0
        func walk(_ p: JSON) {
            if p.html != nil {
                islands[p.tag, default: 0] += 1
            } else {
                native += 1
                XCTAssertTrue(manager.draws(p.tag) || !p.children.isEmpty, "no concrete pane for \(p.tag)")
            }
            p.children.forEach(walk)
        }
        for ui in session.uis {
            await session.show(ui.name)
            XCTAssertNil(session.notice, "\(ui.name): \(session.notice ?? "")")
            guard let tree = session.tree else { continue }
            if let root = tree.root { walk(root) }
            let image = ImageRenderer(content: MoldableContent(session: session, manager: manager).frame(width: 900)).nsImage
            XCTAssertNotNil(image, ui.name)
            if let dir = ProcessInfo.processInfo.environment["MOLDABLE_SNAPSHOTS"], let tiff = image?.tiffRepresentation,
                let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("server-\(ui.name).png"))
            }
        }
        print("drawn: \(session.uis.count) UIs, \(native) native panes, islands \(islands)")

        // offline: copied, then drawn from the copy with the server out of reach
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("moldable-server-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let flaky = Flaky(HTTPTransport(base: base, token: ProcessInfo.processInfo.environment["MOLDABLE_TOKEN"]))
        let reader = Session(transport: flaky, core: try Core(), cache: OfflineCache(directory: dir))
        let kept = await reader.sync()
        XCTAssertEqual(kept, session.uis.count, reader.notice ?? "")
        var online: [String: PaneTree] = [:]
        for ui in reader.uis { await reader.show(ui.name); online[ui.name] = reader.tree }
        flaky.down = true
        var same: [String] = [], differ: [String] = []
        for ui in reader.uis {
            await reader.show(ui.name)
            XCTAssertTrue(reader.offline, ui.name)
            XCTAssertNotNil(reader.tree?.root, "\(ui.name) is drawn offline: \(reader.notice ?? "")")
            (reader.tree == online[ui.name] ? { same.append(ui.name) } : { differ.append(ui.name) })()
        }
        print("offline: \(kept) UIs copied; the same as online: \(same); differing (capabilities only the server has): \(differ)")
        flaky.down = false

        // a tap over HTTP: in Browse, a type tapped fills the views waiting for one
        if session.uis.contains(where: { $0.name == "browse" }) {
            await session.show("browse")
            func first(_ p: JSON) -> JSON? {
                for row in p["rows"]?.array ?? [] { if let c = row[0], c.isPresentation { return c } }
                return p.children.lazy.compactMap(first).first
            }
            let kind = try XCTUnwrap(session.tree?.root.flatMap(first), "a presentation in Browse")
            XCTAssertNotNil(session.pointerDoc("select", on: kind))
            await session.gesture("select", on: kind)
            XCTAssertNil(session.notice, session.notice ?? "")
            // what a slot holds: an entity's ref, a plain value with its mark (as in the browser)
            let mark = kind["value"]?.bool == true ? "=" : ""
            XCTAssertEqual(session.state["type"]?.string, kind["object"]?.string.map { mark + $0 })
            let waiting = (session.tree?.root?.children ?? []).flatMap(\.children).filter { $0["waiting"]?.array?.contains("type") == true }
            XCTAssertTrue(waiting.isEmpty, "nothing waits for the type now")
        }
    }
}

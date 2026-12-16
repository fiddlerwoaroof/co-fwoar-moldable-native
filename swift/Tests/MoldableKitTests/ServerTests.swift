import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// Against a running server, where $MOLDABLE_SERVER names one (skipped otherwise):
/// every UI it lists is drawn from the pane tree it serves, and every native pane
/// in them has a concrete view here.
@MainActor
final class ServerTests: XCTestCase {
    /// A tree drawn again by a real server comes without the panes held, and with them
    /// put back it is the tree the server draws whole; and the server says which tested
    /// translators apply.
    func testAServerLeavesOutThePanesHeld() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOLDABLE_SERVER"], let base = URL(string: address) else {
            throw XCTSkip("set MOLDABLE_SERVER to a moldable server's address")
        }
        let transport = HTTPTransport(base: base, token: ProcessInfo.processInfo.environment["MOLDABLE_TOKEN"])
        let names = try await transport.listing().map(\.name)
        let name = try XCTUnwrap(names.first { $0 == "browse" } ?? names.first)
        let first = try await transport.panes(name: name, state: [:])
        let known = try XCTUnwrap(first.tokens, "\(name)'s panes say their tokens")
        XCTAssertEqual(known["root"]?.string, first.root?["token"]?.string)

        // nothing changed: the whole tree is one the port holds
        let again = try await transport.panes(name: name, state: [:], known: known)
        XCTAssertEqual(again.root?["reuse"], true, "the root is left out")
        XCTAssertEqual(again.reusing(first), first)

        // a slot changed: what reads it is sent, the rest left out, and put back it is
        // the tree asked for whole
        let slot = try XCTUnwrap(first.state.object?.keys.sorted().first, "\(name) has a slot")
        let state: JSON = .object([slot: .slotValue("held")])
        let whole = try await transport.panes(name: name, state: state)
        let partial = try await transport.panes(name: name, state: state, known: known)
        XCTAssertNotEqual(partial.root?["reuse"], true)
        var left = 0
        func count(_ x: JSON) {
            if x["reuse"]?.bool == true { left += 1 }
            x.object?.values.forEach(count)
            x.array?.forEach(count)
        }
        if let root = partial.root { count(root) }
        XCTAssertEqual(partial.reusing(first), whole)
        print("held: \(known.object?.count ?? 0) panes of \(name); with \(slot) changed, \(left) left out")

        // a tree asked for without tokens says none (what it always was)
        var plain = transport
        plain.keepsPanes = false
        let untold = try await plain.panes(name: name, state: [:])
        XCTAssertNil(untold.tokens)

        // and the tested translators, asked of the server
        let said = try await transport.applicable(name: name, objects: first.objects)
        XCTAssertNotNil(said?.object, "an answer, by translator")
    }

    /// A view an inspector left pending, asked of a real server: its data comes, and the
    /// core makes its pane of it (a session with no copy has nothing else to make it from).
    func testAServerAnswersForAViewLeftPending() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOLDABLE_SERVER"], let base = URL(string: address) else {
            throw XCTSkip("set MOLDABLE_SERVER to a moldable server's address")
        }
        let session = Session(
            transport: HTTPTransport(base: base, token: ProcessInfo.processInfo.environment["MOLDABLE_TOKEN"]),
            core: Core())
        await session.refreshListing()
        var made = 0
        func pending(_ x: JSON) -> [JSON] {
            if x["pending"] != nil { return [x] }
            return (x.object?.values.flatMap(pending) ?? []) + (x.array?.flatMap(pending) ?? [])
        }
        for ui in session.uis {
            await session.show(ui.name, state: ui.name == "inspect" ? ["path": "component:table"] : [:])
            guard let tree = session.tree, let root = tree.root else { continue }
            XCTAssertNotNil(tree.extras["basis"], "what \(ui.name) was drawn over")
            for entry in pending(root) {
                let pane = try await session.view(entry)
                XCTAssertNotNil(pane, "\(ui.name): \(entry["tag"]?.string ?? "")")
                made += 1
            }
        }
        print("\(made) views left pending, asked for and made")
        XCTAssertGreaterThan(made, 0)
    }

    func testEveryUIAServerOffersIsDrawn() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOLDABLE_SERVER"], let base = URL(string: address) else {
            throw XCTSkip("set MOLDABLE_SERVER to a moldable server's address")
        }
        let session = Session(
            transport: HTTPTransport(base: base, token: ProcessInfo.processInfo.environment["MOLDABLE_TOKEN"]),
            core: Core())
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
        let reader = Session(transport: flaky, core: Core(), cache: OfflineCache(directory: dir))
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
            let said1 = await session.answered(for: kind)
            XCTAssertNotNil(said1.hit("select")?["doc"]?.string)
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

import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

#if os(macOS)
import AppKit
import SwiftUI
#endif

/// The designer as iOS and iPadOS draw it (DesignerScreen.swift; ticket:6c6427bb): its bar
/// the command table's, as the Mac's is; its outline a list whose rows take a drop where the
/// core says one goes; a request to a model asked in a sheet that shows the models first.
@MainActor
final class DesignerScreenTests: XCTestCase {
    private func opened(models: JSON? = nil) async throws -> (Designer, Designed) {
        let server = try Designed(LocalTransport(core: try Fixtures.core(), documents: [:]))
        server.models = models
        if models != nil { server.session = ["auth": false, "signed_in": false, "ops": ["read", "edit", "design", "ask"]] }
        let designer = Designer("/ui/page?design=1", beside: Session(transport: server, core: try Fixtures.core()))
        await designer.open()
        return (designer, server)
    }

    func testTheBarIsTheCommandTablesOnEitherPort() async throws {
        let (designer, _) = try await opened()
        let items = designer.barItems()
        XCTAssertEqual(
            items.map(\.id),
            designer.session.toolbarCommands.map(\.name).filter { name in
                // (of a switch's two states, the one that applies)
                !(designer.session.toolbarCommands.first { $0.name == name }!.isToggle && !designer.enabled(name))
            })
        XCTAssertTrue(items.contains { $0.id == "designer-hide-properties" })
        XCTAssertFalse(items.contains { $0.id == "designer-show-properties" }, "its twin stands in its place")
        let undo = try XCTUnwrap(items.first { $0.id == "designer-undo" })
        XCTAssertFalse(undo.enabled)
        XCTAssertEqual(undo.help, "Make a change first: there is nothing to undo yet.", "it says what would enable it")
        // a phone's: what edits the copy, and the request to a model, at the bottom
        let phone = designer.barItems { ["design-edits", "design-ask"].contains($0.toolbar ?? "") ? .bottom : .primary }
        XCTAssertEqual(phone.filter { $0.placement == .bottom }.map(\.id), ["designer-undo", "designer-redo", "design-ask"])
        XCTAssertEqual(DesignerScreen.keys["designer-undo"], KeyboardShortcut("z"))
    }

    func testNoModelIsAskedThatWasNotShown() async throws {
        let none = try await opened().0
        XCTAssertNotNil(none.asking?.refusal, "where the server offers none, nothing is asked")
        XCTAssertFalse(DesignerAskSheet(spec: try XCTUnwrap(none.asking)).maySend)

        let models: JSON = ["default": "small", "models": [["id": "large", "label": "Large"], ["id": "small", "label": "Small"]]]
        let (designer, server) = try await opened(models: models)
        let spec = try XCTUnwrap(designer.asking)
        XCTAssertNil(spec.refusal)
        XCTAssertEqual(spec.models.map(\.id), ["large", "small"])
        XCTAssertEqual(spec.chosen, "small", "the default chosen")
        XCTAssertFalse(DesignerAskSheet(spec: spec).maySend, "nothing typed, nothing sent")
        let before = server.posts.count
        spec.send("make the heading larger", "large")
        for _ in 0..<100 where server.posts.count == before { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(server.posts.last?.body["model"], "large", "the model chosen, and no other")
    }

    func testTheOutlineIsAListWhoseRowsTakeADropWhereTheCoreSays() async throws {
        let (designer, server) = try await opened()
        let rows = DesignerOutlineRow.rows(designer.shown["outline"]?["gadget"] ?? [:])
        let root = try XCTUnwrap(rows.first)
        XCTAssertEqual(root.id, "")
        XCTAssertNil(root.drag, "the root is not taken hold of")
        XCTAssertEqual(rows.dropFirst().first?.id, "0", "each row before its children")
        XCTAssertEqual(rows.first { $0.id == "1,0" }?.depth, 2)
        XCTAssertEqual(rows.first { $0.id == "1,0" }?.parent, "1")
        XCTAssertTrue(rows.allSatisfy { $0.place(among: designer.drops, nearTop: false) == nil }, "nothing is held")

        await designer.drag(["move": "0"])
        let row = { (id: String) in try XCTUnwrap(rows.first { $0.id == id }) }
        XCTAssertEqual(try row("1").place(among: designer.drops, nearTop: false)?["parent"], "1", "a container takes it into itself")
        XCTAssertNil(try row("0").place(among: designer.drops, nearTop: true), "where it is already is no place")
        let third = try XCTUnwrap(rows.first { $0.parent == "" && $0.position == 2 })
        let command = try XCTUnwrap(third.place(among: designer.drops, nearTop: true)?["command"])
        XCTAssertEqual(command, ["design-edit", ["move-node", [0], [], 2]], "near its top edge, before the row it is let go on")
        await designer.drop(command)
        XCTAssertEqual(server.posts.last?.body["commands"], [["move-node", [0], [], 2]])
        XCTAssertTrue(designer.drops.isEmpty)
    }

    #if os(macOS)
    /// It is drawn whole: the outline, the copy, the bar (where $MOLDABLE_SNAPSHOTS names a
    /// directory, to an image; the Mac draws a split view as iPadOS's regular width does).
    func testTheScreenIsDrawn() async throws {
        let (designer, _) = try await opened()
        await designer.run(["design-select", "0"])
        var left = false
        let host = NSHostingView(rootView: DesignerScreen(designer: designer, manager: .standard()) { left = true })
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 720)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        for _ in 0..<5 { try await Task.sleep(for: .milliseconds(40)) }
        XCTAssertFalse(left)
        XCTAssertGreaterThan(host.fittingSize.width, 0)
        guard let dir = ProcessInfo.processInfo.environment["MOLDABLE_SNAPSHOTS"] else { return }
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        try XCTUnwrap(image.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("designer-screen.png"))
    }
    #endif
}

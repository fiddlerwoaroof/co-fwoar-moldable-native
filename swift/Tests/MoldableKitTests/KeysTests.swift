import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

/// A key pressed with no modifier runs what the table in force binds it to, as the
/// browser's loop runs it (facts#cfa487f0): which key runs what is the core's
/// (`Session.command(forKey:)`), and the main scroll is moved by the `:scroll` effect.
@MainActor
final class KeysTests: XCTestCase {
    static let paging = """
        {:ui/title "Paging"
         :ui/state {:who nil}
         :ui/commands {:down {:doc "Scroll down a page" :args [] :do [[:scroll "page-down"]] :key "PageDown"}
                       :top  {:doc "Scroll to the top" :args [] :do [[:scroll "top"]] :key "Home"}
                       :pick {:doc "Pick" :args [] :do [[:clear :who]] :key "p"}
                       :find {:doc "Find" :args [] :do [[:clear :who]] :keys "cmd+f"}}
         :ui/layout [:stack [:button {:command [:top] :label "Top"}]]}
        """

    func session() async throws -> Session {
        let s = Session(
            transport: LocalTransport(core: try Fixtures.core(), documents: ["paging": (title: "Paging", source: KeysTests.paging)]),
            core: try Fixtures.core())
        await s.refreshListing()
        await s.show("paging")
        await s.settled()
        return s
    }

    func testAKeyRunsTheCommandTheTableBindsItTo() async throws {
        let s = try await session()
        XCTAssertEqual(s.command(forKey: "PageDown"), "down")
        XCTAssertEqual(s.command(forKey: "Home"), "top")
        XCTAssertEqual(s.command(forKey: "p"), "pick")
        XCTAssertNil(s.command(forKey: "End"), "a key the table binds nothing to is the platform's")
        XCTAssertNil(s.command(forKey: "f"), "a chord is not a bare key")

        XCTAssertTrue(s.press("PageDown"))
        for _ in 0..<50 where s.scrollings == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(s.scrollAsked, "page-down")
        XCTAssertEqual(s.scrollings, 1)
        XCTAssertNil(s.notice, "the scroll is the session's to do")

        XCTAssertFalse(s.press("End"))
        XCTAssertEqual(s.scrollings, 1)
    }

    func testTheMainScrollGoesWhereItIsAsked() {
        // 1000 to move through, a page of 300
        XCTAssertEqual(scrolled("top", at: 450, extent: 1000, page: 300), 0)
        XCTAssertEqual(scrolled("bottom", at: 450, extent: 1000, page: 300), 1000)
        XCTAssertEqual(scrolled("page-down", at: 450, extent: 1000, page: 300), 750)
        XCTAssertEqual(scrolled("page-down", at: 900, extent: 1000, page: 300), 1000, "never past the end")
        XCTAssertEqual(scrolled("page-up", at: 100, extent: 1000, page: 300), 0, "never above the top")
        XCTAssertEqual(scrolled("bottom", at: 0, extent: -20, page: 300), 0, "what fits has nowhere to go")
        XCTAssertNil(scrolled("sideways", at: 0, extent: 1000, page: 300))
        // a page keeps a strip in sight, and is never less than half
        XCTAssertEqual(pageLength(visible: 600, overlap: 40), 560)
        XCTAssertEqual(pageLength(visible: 60, overlap: 40), 30)
    }

    #if os(macOS)
    func testAKeyPressedIsNamedAsTheFrameworkNamesIt() throws {
        func press(_ chars: String, _ special: Int? = nil, _ flags: NSEvent.ModifierFlags = []) -> NSEvent? {
            let text = special.map { String(UnicodeScalar(UInt16($0)).map(Character.init) ?? " ") } ?? chars
            return NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)
        }
        XCTAssertEqual(press("", NSPageDownFunctionKey, .function).flatMap(KeyPress.name), "PageDown")
        XCTAssertEqual(press("", NSHomeFunctionKey, .function).flatMap(KeyPress.name), "Home")
        XCTAssertEqual(press("", NSEndFunctionKey).flatMap(KeyPress.name), "End")
        XCTAssertEqual(press("", NSPageUpFunctionKey).flatMap(KeyPress.name), "PageUp")
        XCTAssertEqual(press("r").flatMap(KeyPress.name), "r")
        XCTAssertNil(press("r", nil, .command).flatMap(KeyPress.name), "a chord is the menu bar's")
        XCTAssertNil(press("", NSPageDownFunctionKey, .option).flatMap(KeyPress.name))
        XCTAssertTrue(KeyPress.isTyping(NSTextField()))
        let prose = NSTextView()
        prose.isEditable = false
        XCTAssertFalse(KeyPress.isTyping(prose), "selectable text is not typed into")
        XCTAssertFalse(KeyPress.isTyping(nil))
    }
    #endif
}

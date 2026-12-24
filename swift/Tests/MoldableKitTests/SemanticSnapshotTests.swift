import SwiftUI
import XCTest

@testable import MoldableCore
@testable import MoldableSwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The semantic combinators drawn by the platform itself — in a window, so what AppKit or
/// UIKit draws (a split view's divider, a menu's button) is drawn too, as an image renderer
/// would not — and written as PNGs where $MOLDABLE_SNAPSHOTS names a directory (for a person
/// to look at; nothing is compared). Ticket 3ec6ecec.
@MainActor
final class SemanticSnapshotTests: XCTestCase {
    private static let document = """
        {:ui/title "Combinators"
         :ui/state {:who nil :q nil}
         :ui/slots {:who {:type :person}}
         :ui/sources {:people {:query [:find ?p ?b :where [?p :person/born ?b]]}}
         :ui/commands {:pick {:doc "Read about them" :args [[:who :person]] :do [[:set :who :who]]}}
         :ui/translators [{:from :person :gesture :select :command [:pick :object]}]
         :ui/layout [:stack
                     [:form {:label "What to look for"}
                      [:input {:slot :q :label "look for" :placeholder "what to look for…"}]
                      [:actions {:label "How to look"}
                       [:button {:command [:set-slot :q "=everything"] :label "Look everywhere" :primary true}]
                       [:button {:command [:set-slot :q "=semantic"] :label "Only by meaning"}]
                       [:button {:command [:set-slot :q "=lexical"] :label "Only by the words"}]]]
                     [:list-detail
                      [:table {:source :people :title "Born"}]
                      [:inspector {:slot :who :empty "Click someone to read about them."}]]]}
        """

    private func session() async throws -> Session {
        var docs: [String: (title: String, source: String)] = [:]
        for d in try Fixtures.documents() where !d.name.contains("-") { docs[d.name] = (d.name, d.source) }
        docs["combinators"] = ("Combinators", Self.document)
        let s = Session(transport: LocalTransport(core: try Fixtures.core(), documents: docs), core: try Fixtures.core())
        await s.refreshListing()
        await s.show("combinators", state: ["who": "ada"])
        return s
    }

    func testTheCombinatorsAreDrawnByThePlatform() async throws {
        let s = try await session()
        let root = try XCTUnwrap(s.tree?.root)
        func buttons(_ p: JSON) -> [JSON] { (p.tag == "button" ? [p] : []) + p.children.flatMap(buttons) }
        XCTAssertEqual(buttons(root).map { $0["gadget"]?["primary"]?.bool == true }, [true, false, false])
        guard let dir = ProcessInfo.processInfo.environment["MOLDABLE_SNAPSHOTS"] else { return }
        #if os(macOS)
        // (in a scroll view, as a page is: what a split view does there is what is looked at)
        for (width, name) in [(1000.0, "combinators-mac"), (560.0, "combinators-mac-narrow")] {
            let view = ScrollView { MoldableContent(session: s) }
                .frame(width: width, height: 900)
                // (drawn as in the window being read: a test's window is never the key one, and an
                // inactive window draws its principal button grey)
                .environment(\.controlActiveState, .key)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.setContentSize(NSSize(width: width, height: 900))
            // (off the screen, so it takes nothing from the person at the machine)
            window.setFrameOrigin(NSPoint(x: -10000, y: 0))
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(800))
            // (the window server's picture of the window: a view's own cache leaves out what
            // AppKit draws of a split view inside SwiftUI's drawing)
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), "\(dir)/\(name).png"]
            try capture.run()
            capture.waitUntilExit()
        }
        #else
        // (where the test target is built for iOS: drawn by the layers, as a window with no
        // scene is never put on a screen; the detail chosen is pushed, and drawn alone)
        for (width, name, chosen) in [
            (390.0, "combinators-iphone", false), (300.0, "combinators-iphone-narrow", false),
            (700.0, "combinators-iphone-wide", false), (390.0, "combinators-iphone-chosen", true),
        ] {
            await s.show("combinators", state: chosen ? ["who": "ada"] : [:])
            let size = CGSize(width: width, height: 800)
            let view = NavigationStack { ScrollView { MoldableContent(session: s) } }
            let controller = UIHostingController(rootView: view)
            let window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(800))
            controller.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(size: size).image { controller.view.layer.render(in: $0.cgContext) }
            try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        #endif
    }
}

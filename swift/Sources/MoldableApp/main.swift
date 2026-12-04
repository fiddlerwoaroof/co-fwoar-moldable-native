// moldable-app: the generic app (the counterpart of co.fwoar.moldable.run). It opens a
// moldable server, lists its UIs and draws the one chosen with SwiftUI.
//
//   ./swift.sh run moldable-app [SERVER]     (default http://127.0.0.1:8799, or $MOLDABLE_SERVER)
//
// A token, when the server needs one beyond what it grants anyone, is $MOLDABLE_TOKEN.
#if os(macOS)
import SwiftUI
import AppKit
import MoldableCore
import MoldableSwiftUI

@MainActor
func makeSession() -> Session {
    let env = ProcessInfo.processInfo.environment
    let address = CommandLine.arguments.dropFirst().first ?? env["MOLDABLE_SERVER"] ?? "http://127.0.0.1:8799"
    let base = URL(string: address)!
    let transport = HTTPTransport(base: base, token: env["MOLDABLE_TOKEN"])
    do {
        // what is copied to read offline is kept per server, under Application Support
        return Session(transport: transport, core: try Core(), cache: OfflineCache.forServer(base))
    } catch {
        fatalError("the core did not start: \(error)")
    }
}

struct MoldableApp: App {
    @State private var session = makeSession()

    init() {
        // run from a terminal, it is still an app with a window and a Dock icon
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    var body: some Scene {
        WindowGroup("Moldable") {
            MoldableBrowser(session: session).frame(minWidth: 800, minHeight: 500)
        }
        .commands { MoldableCommands() }
    }
}

MoldableApp.main()
#else
// the iOS app is an Xcode project of its own (it needs a bundle); this executable is the Mac's
print("moldable-app runs on macOS")
#endif

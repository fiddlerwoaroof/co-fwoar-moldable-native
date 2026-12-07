import MoldableCore
import MoldableSwiftUI
import SwiftUI

/// The iOS app: a server's address, then its UIs. The address is kept; what is
/// copied to read offline is kept per server. A token, if the server needs one
/// beyond what it grants anyone, goes in the Keychain (to come, with pairing).
@main
struct MoldableApp: App {
    @AppStorage("server") private var server = ""

    var body: some Scene {
        WindowGroup {
            if let base = URL(string: server), base.scheme != nil, let session = Sessions.shared.session(for: base) {
                MoldableBrowser(session: session) { server = "" }
            } else {
                ServerForm(server: $server)
            }
        }
        // the command table's menus: on an iPad, its keys too (held ⌘ lists them)
        .commands { MoldableCommands() }
    }
}

/// One session per server, made once.
@MainActor
final class Sessions {
    static let shared = Sessions()
    private var made: [URL: Session] = [:]

    func session(for base: URL) -> Session? {
        if let s = made[base] { return s }
        guard let core = try? Core() else { return nil }
        let s = Session(transport: HTTPTransport(base: base), core: core, cache: OfflineCache.forServer(base))
        made[base] = s
        return s
    }
}

struct ServerForm: View {
    @Binding var server: String
    @State private var typed = "http://"

    private var trimmed: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func open() {
        if URL(string: trimmed)?.host != nil { server = trimmed }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://host:8799", text: $typed)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onSubmit(open)
                } footer: {
                    Text("A moldable server: the framework's own application, or a wiki.")
                }
                Button("Open", action: open).disabled(URL(string: trimmed)?.host == nil)
            }
            .navigationTitle("Moldable")
        }
    }
}

import MoldableCore
import SwiftUI

// An object described — the framework's `describe`: every fact the graph holds of it.
// The session keeps the UI `describe` drawn for it (`Session.described`); here it is
// shown in a sheet over what is shown, closed by Done, as the browser shows it in a
// sheet of its own. It routes nowhere: the address and the history stay as they are.

struct Describing: ViewModifier {
    let session: Session
    let manager: FrameManager

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { session.described }, set: { session.described = $0 })) { described in
            NavigationStack {
                ScrollView {
                    if let root = described.tree.root {
                        PaneContext(session: session, manager: manager).draw(root).padding()
                    }
                }
                .navigationTitle(described.title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { session.described = nil }
                    }
                }
            }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 360)
            #endif
        }
    }
}

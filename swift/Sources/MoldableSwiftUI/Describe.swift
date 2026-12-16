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
                        PaneContext(session: session, manager: manager, drawn: DrawnUI(name: "describe", tree: described.tree))
                            .draw(root).padding()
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

// A view molded where it is — the framework's `design`, an inspector's "design this
// view". The designer is the server's own (the web's): it is shown in a sheet over what
// is shown, through the session's transport as the HTML version is, at the address the
// web's link has; nothing of what is shown is left — its state, its address, the history
// stay — and when the sheet closes it is drawn again (`Session.molded`), the view as it
// was just saved.

struct Molding: ViewModifier {
    let session: Session

    func body(content: Content) -> some View {
        content.sheet(
            item: Binding(get: { session.molding }, set: { if $0 == nil { Task { await session.molded() } } })
        ) { molding in
            HTMLVersion(session: session, address: molding.address)
        }
    }
}

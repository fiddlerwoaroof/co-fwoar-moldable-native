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

// A view or a UI molded — the framework's `design`, an inspector's "design this view", and
// `design-ui`. On the Mac it is the designer's own window (DesignerWindow.swift), beside what
// is shown, which is drawn again each time the copy is saved. Where there is no native
// designer — on iOS, and for a server too old to draw a copy for one — it is the server's
// own, the web's, in a sheet over what is shown, through the session's transport as the HTML
// version is, at the address the web's link has; when the sheet closes what is shown is
// drawn again (`Session.molded`). Either way nothing of it is left: its state, its address,
// the history stay.

struct Molding: ViewModifier {
    let session: Session
    var manager: FrameManager?
    #if os(macOS)
    @State private var web: MoldedView?
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .onChange(of: session.molding, initial: true) {
                guard let molded = session.takeMolding() else { return }
                Designers.shared.open(molded, beside: session, manager: manager ?? .standard()) { web = molded }
            }
            .sheet(
                item: $web, onDismiss: { Task { await session.moldedBeside() } },
                content: { HTMLVersion(session: session, address: $0.address) })
        #else
        content.sheet(
            item: Binding(get: { session.molding }, set: { if $0 == nil { Task { await session.molded() } } })
        ) { molding in
            HTMLVersion(session: session, address: molding.address)
        }
        #endif
    }
}

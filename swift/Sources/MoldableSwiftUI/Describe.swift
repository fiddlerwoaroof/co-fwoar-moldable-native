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
// is shown, which is drawn again each time the copy is saved; on iOS and iPadOS it covers what
// is shown (DesignerScreen.swift), which is drawn again when it is left. For a server too old
// to draw a copy for a port, it is the server's own designer, the web's, in a sheet over what
// is shown, through the session's transport as the HTML version is, at the address the web's
// link has. Either way nothing of it is left: its state, its address, the history stay.

struct Molding: ViewModifier {
    let session: Session
    var manager: FrameManager?
    @State private var web: MoldedView?
    #if os(iOS)
    @State private var designing: Designing?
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
        content
            .onChange(of: session.molding, initial: true) {
                guard designing == nil, let molded = session.takeMolding() else { return }
                let designer = Designer(molded.address, beside: session)
                designing = Designing(molded: molded, designer: designer)
                Task { await designer.open() }
            }
            .fullScreenCover(
                item: $designing, onDismiss: { Task { await session.moldedBeside() } },
                content: { item in
                    DesignerScreen(designer: item.designer, manager: manager ?? .standard(), leave: { designing = nil })
                        .onChange(of: item.designer.isElsewhere) { _, elsewhere in
                            // (the server's own designer, where it draws no copy for a port)
                            guard elsewhere else { return }
                            designing = nil
                            web = item.molded
                        }
                }
            )
            .sheet(
                item: $web, onDismiss: { Task { await session.moldedBeside() } },
                content: { HTMLVersion(session: session, address: $0.address) })
        #endif
    }
}

#if os(iOS)
/// A designer open over what is shown.
private struct Designing: Identifiable {
    let molded: MoldedView
    let designer: Designer
    var id: String { molded.address }
}
#endif

import CoreTransferable
import MoldableCore
import SwiftUI
import UniformTypeIdentifiers

// Dragging an object of the framework, and dropping it on another. What a drop does is
// the core's: the :drop translator for what is dragged and what it is let go on
// (`Session.drop`), run as a click's command is run. This port only carries the
// presentation and says where a drop is offered.

extension UTType {
    /// An object of the framework, as its presentation's JSON: what a presentation or a
    /// table's row dragged carries.
    public static let moldablePresentation = UTType(exportedAs: "co.fwoar.moldable.presentation", conformingTo: .json)
}

/// A presentation being dragged: to another presentation, as itself; to anywhere
/// else, as its title.
public struct PresentationItem: Transferable, Sendable {
    public let json: JSON

    public init(_ json: JSON) { self.json = json }

    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .moldablePresentation) { item in
            Data(item.json.serialized.utf8)
        } importing: { data in
            PresentationItem(try JSON.parse(String(decoding: data, as: UTF8.self)))
        }
        ProxyRepresentation(exporting: \.json.presentationTitle)
    }
}

/// A presentation that something may be dropped on (a :drop translator names one of
/// its types): it takes a presentation dropped on it, lit while one it takes is held over it,
/// and runs what the core says the drop does.
struct DropTarget: ViewModifier {
    let presentation: JSON
    let ctx: PaneContext
    @State private var targeted = false

    func body(content: Content) -> some View {
        if ctx.session.answer(for: presentation).drops {
            content
                .background {
                    if targeted { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2).padding(-3) }
                }
                .dropDestination(for: PresentationItem.self) { items, _ in
                    guard let dragged = items.first?.json, dragged != presentation, ctx.session.takes(dragged, onto: presentation)
                    else { return false }
                    let given = ctx.given
                    let session = ctx.session
                    Task { await session.drop(dragged, onto: presentation, given: given) }
                    return true
                } isTargeted: {
                    // (lit only where what is dragged would be taken)
                    targeted = $0 && ctx.session.takesDragged(onto: presentation)
                }
        } else {
            content
        }
    }
}

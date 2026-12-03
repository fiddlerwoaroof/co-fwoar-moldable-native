import MoldableCore
import SwiftUI

/// An object on the screen, as the framework presents it: a tap is the `select`
/// gesture, and the menu (a right click on the Mac, a long press on a touch screen)
/// lists every command a translator offers for it. What a gesture runs is the
/// core's to decide, by the object's type — never this view's.
public struct PresentationView: View {
    public let presentation: JSON
    public let ctx: PaneContext

    public init(_ presentation: JSON, ctx: PaneContext) {
        self.presentation = presentation
        self.ctx = ctx
    }

    public var body: some View {
        let session = ctx.session
        let doc = session.pointerDoc("select", on: presentation)
        Button {
            Task { await session.gesture("select", on: presentation) }
        } label: {
            Text(presentation.presentationTitle)
                .underline(doc != nil, color: .accentColor.opacity(0.4))
        }
        .buttonStyle(.plain)
        .fingerSized()
        .foregroundStyle(doc != nil ? Color.accentColor : Color.primary)
        .disabled(doc == nil && session.menu(for: presentation).isEmpty)
        .help([presentation["type"]?.string, doc.map { "click: \($0)" }].compactMap { $0 }.joined(separator: "  ·  "))
        .contextMenu {
            ForEach(Array(session.menu(for: presentation).enumerated()), id: \.offset) { _, item in
                Button(item["label"]?.string ?? item["command"]?[0]?.string ?? "?") {
                    if let command = item["command"] {
                        Task { await session.run(command, given: ["object": presentation]) }
                    }
                }
            }
        }
        .accessibilityHint(doc ?? "")
    }
}

/// One cell of a view's rows: an object presented, or a plain value as text.
struct Cell: View {
    let cell: JSON
    let ctx: PaneContext

    var body: some View {
        if cell.isPresentation {
            PresentationView(cell, ctx: ctx)
        } else {
            Text(cell.text).textSelection(.enabled)
        }
    }
}

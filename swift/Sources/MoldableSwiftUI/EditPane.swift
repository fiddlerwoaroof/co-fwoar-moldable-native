import MoldableCore
import SwiftUI

/// A value edited in place (`:edit`): the view that edits its kind — the pane's child,
/// made of gadgets that hold what they are given under a live name — and a button that
/// gives what it now holds to the pane's command (`Session.commit(live:)`), enabled once
/// it is not what was drawn. A choice made in a menu is given at once, a field's text
/// on Return (`PaneContext.change`, the text gadget's submit); the button is the way
/// every gadget has, a finger's included.
struct EditPane: View {
    let pane: JSON
    let ctx: PaneContext

    var body: some View {
        let live = pane["edits"]?.string
        VStack(alignment: .leading, spacing: 6) {
            if let label = pane["label"]?.string { Text(label).font(.callout).foregroundStyle(.secondary) }
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
            if let live, let name = pane["changed"]?.array?.first?.string {
                Button("Set") { ctx.commit(live) }
                    .disabled(!ctx.session.uncommitted(live: live) || !ctx.session.enabled(name))
                    .fingerSized()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

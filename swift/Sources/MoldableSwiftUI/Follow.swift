import MoldableCore
import SwiftUI

/// A view whose source is followed (`:follow`: work going on in the background,
/// co.fwoar.moldable.progress), drawn by its kind's maker from the pane the core last
/// made of it: while it is on screen the session follows the source
/// on its one stream (`Session.following`), and when the view goes the source is let go
/// of (the stream is kept for what else follows). The port draws
/// what it is given and decides nothing: what to ask and what each answer makes of the
/// pane are the core's. A pane the tree gives again (the UI drawn again) is followed
/// afresh from it.
struct FollowedPane: View {
    let pane: JSON
    let ctx: PaneContext
    let make: FrameManager.Maker

    /// The pane the core made last, and the one of the tree it was made from.
    private struct Made: Equatable {
        var of: JSON
        var pane: JSON
    }
    @State private var made: Made?

    var body: some View {
        make(made.flatMap { $0.of == pane ? $0.pane : nil } ?? pane, ctx)
            .task(id: pane) {
                let session = ctx.session
                guard let asked = await session.followAsked(pane) else { return }
                for await next in session.following(pane, asked: asked) {
                    made = Made(of: pane, pane: next)
                }
            }
    }
}

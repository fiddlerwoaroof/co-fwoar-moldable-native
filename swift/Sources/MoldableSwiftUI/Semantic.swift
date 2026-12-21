import MoldableCore
import SwiftUI

// The semantic combinators (co.fwoar.moldable.layout): a document says what its parts are
// for — actions, a summary, parts read together, a collection and what is chosen from it,
// a form — and this port lays each out as the platform does. Nothing a pane carries says
// how wide a part is: that is decided here, from what the part is.

extension FrameManager {
    func registerSemanticPanes() {
        register("actions") { p, c in AnyView(ActionsPane(pane: p, ctx: c)) }
        // an object's moves are a group of actions too
        register("moves") { p, c in AnyView(ActionsPane(pane: p, ctx: c)) }
        register("summary") { p, c in AnyView(SummaryPane(pane: p, ctx: c)) }
        register("together") { p, c in AnyView(TogetherPane(pane: p, ctx: c)) }
        register("list-detail") { p, c in AnyView(ListDetailPane(pane: p, ctx: c)) }
        register("form") { p, c in AnyView(FormPane(pane: p, ctx: c)) }
    }
}

/// What can be done here: its buttons left to right, each as wide as its label, wrapping
/// where the box is narrow.
struct ActionsPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        WrappingRow(spacing: 8) {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(pane["label"]?.string ?? "Actions")
    }
}

/// Figures about one object, read at a glance: a stat is its figure and what it counts,
/// with none of a view's chrome, as many to a line as there is room for.
struct SummaryPane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 7 * em), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 12) {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in
                // (a view made of one stat — a count — is its figure too)
                if let stat = Self.figure(child) { StatPane(pane: stat) } else { ctx.draw(child) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(pane["label"]?.string ?? "Summary")
    }

    /// The stat a part is, or the one stat it is made of.
    static func figure(_ part: JSON) -> JSON? {
        if part.tag == "stat" { return part }
        return part.children.count == 1 ? figure(part.children[0]) : nil
    }
}

/// How much of a line a part is given beside others, from what it is: what has columns
/// to show (a table, a tree, a graph, a timeline) twice what a list or a figure is.
func semanticWeight(_ part: JSON) -> Double {
    ["table", "tree", "graph", "timeline", "inspector", "object-view"].contains(part.tag) ? 2 : 1
}

/// Related parts read together: side by side where there is room, one after another
/// where there is not.
struct TogetherPane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16
    var body: some View {
        RatioRow(weights: pane.children.map(semanticWeight), spacing: 16, top: true, least: 14 * em) {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
        }
    }
}

/// A collection and what is chosen from it: beside each other where there is room, the
/// collection first and the narrower; one above the other where there is not.
struct ListDetailPane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16
    var body: some View {
        RatioRow(weights: [2, 3], spacing: 20, top: true, least: 16 * em) {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
        }
    }
}

/// Values asked for together, one after another, at a width a form is read at.
struct FormPane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
        }
        .frame(maxWidth: 36 * em, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(pane["label"]?.string ?? "")
    }
}

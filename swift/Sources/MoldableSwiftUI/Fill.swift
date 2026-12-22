import MoldableCore
import SwiftUI

// A stack, and a stack that fills (`:fill`, co.fwoar.moldable.ui): as tall as its container has room
// for — the window's scroll, as the web's is the window — its rows sharing that height
// by their `:grow` (1 where a row says none), and what is in a row scrolling in its own
// box; what is not a row keeps its own height. It is for a screen of long lists, side by
// side. Where the box is too narrow for a row's children side by side (a phone), nothing
// is filled: the rows are one under another, each as tall as it is, and the page scrolls
// — as the web's rows wrap.

/// Children one under another; with `:fill`, sharing the height there is (`FillPane`).
struct StackPane: View {
    let pane: JSON
    let ctx: PaneContext
    @Environment(\.stackSpacing) private var spacing
    var body: some View {
        if pane["fill"]?.bool == true {
            FillPane(pane: pane, ctx: ctx)
        } else {
            plain
        }
    }

    /// Children one under another, each as tall as it is; one that draws nothing (a text
    /// whose source has no rows) keeps no room, as on the web.
    var plain: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in
                if !drawsNothing(child) { ctx.draw(child) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Whether a pane draws nothing at all: a text or a label with no text (its source had
/// no rows), which the web draws as no element.
func drawsNothing(_ pane: JSON) -> Bool {
    guard pane.tag == "text" || pane.tag == "label" else { return false }
    return (pane["text"]?.array ?? []).allSatisfy { $0.text.isEmpty }
}

extension EnvironmentValues {
    /// The room between the children of a stack: less inside an item of a list, whose
    /// parts are read as one.
    @Entry var stackSpacing: CGFloat = 14
}

/// A column whose children marked with a share divide the height left by the others.
struct FillColumn: Layout {
    /// One per child: its share of the height (a row's `:grow`), or nil for a child that
    /// keeps its own height.
    var shares: [Double?]
    var spacing: CGFloat

    /// The height each child is given in a column `total` tall: one with a share (`shares`)
    /// its part of what the others (`own`: each one's own height) and the spacing leave;
    /// never less than nothing, where the others leave none.
    static func heights(shares: [Double?], own: [CGFloat], total: CGFloat, spacing: CGFloat) -> [CGFloat] {
        let n = own.count
        func share(_ at: Int) -> Double? { shares.indices.contains(at) ? shares[at].map { max($0, 0) } : nil }
        let fixed = (0..<n).reduce(CGFloat(0)) { $0 + (share($1) == nil ? own[$1] : 0) }
        let sum = (0..<n).reduce(0.0) { $0 + (share($1) ?? 0) }
        let room = max(0, total - fixed - spacing * CGFloat(max(0, n - 1)))
        return (0..<n).map { i in
            guard let share = share(i) else { return own[i] }
            return sum > 0 ? room * CGFloat(share / sum) : 0
        }
    }

    private func heights(in size: CGSize, _ subviews: Subviews) -> [CGFloat] {
        let own = subviews.enumerated().map { i, view in
            shares.indices.contains(i) && shares[i] != nil
                ? 0 : view.sizeThatFits(ProposedViewSize(width: size.width, height: nil)).height
        }
        return Self.heights(shares: shares, own: own, total: size.height, spacing: spacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 600
        if let height = proposal.height, height.isFinite { return CGSize(width: width, height: height) }
        // asked with no height: what its children are when each is as tall as it is
        let hs = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: hs.reduce(0, +) + spacing * CGFloat(max(0, hs.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (view, h) in zip(subviews, heights(in: bounds.size, subviews)) {
            view.place(
                at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: h))
            y += h + spacing
        }
    }
}

/// A `:fill` stack drawn: see the top of the file.
struct FillPane: View {
    let pane: JSON
    let ctx: PaneContext
    /// The width it was given, once known.
    @State private var width: CGFloat?
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16

    /// A row's share of the height: its `:grow`, 1 where it says none; nil for what is
    /// not a row.
    static func share(_ child: JSON) -> Double? {
        child.tag == "row" ? (child["grow"]?.number ?? 1) : nil
    }

    /// Whether every row has room for its children side by side in `width`.
    static func roomy(_ pane: JSON, width: CGFloat) -> Bool {
        pane.children.allSatisfy { child in
            child.tag != "row" || RowPane.layout(child, top: false).sideBySide(width, child.children.count)
        }
    }

    var body: some View {
        Group {
            if Self.roomy(pane, width: width ?? .infinity) {
                FillColumn(shares: pane.children.map(Self.share), spacing: 14) {
                    ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in
                        if child.tag == "row" {
                            // each cell as tall as the row, what is in it scrolling in the cell
                            let row = RowPane.layout(child, top: false)
                            row {
                                ForEach(Array(child.children.enumerated()), id: \.offset) { _, cell in
                                    ScrollView { ctx.draw(cell).frame(maxWidth: .infinity, alignment: .topLeading) }
                                }
                            }
                        } else {
                            ctx.draw(child)
                        }
                    }
                }
                // (the web's least: 20rem)
                .containerRelativeFrame(.vertical, alignment: .top) { height, _ in max(20 * em, height) }
            } else {
                StackPane(pane: pane, ctx: ctx).plain
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
    }
}

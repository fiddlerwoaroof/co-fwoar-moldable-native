import SwiftUI

/// Children side by side, each given a share of the width by its weight — or, where
/// the width it is given leaves a child less than `cell`, one under another, as the
/// web's row wraps (its cells need 13rem). It decides by the width it is given, not
/// by what its children would like: asked for its size with no width (a scroll view,
/// `ViewThatFits`), it says what side by side needs at the least.
struct RatioRow: Layout {
    var weights: [Double]
    var spacing: CGFloat
    var top: Bool
    /// The least a child is given side by side.
    var cell: CGFloat = 220

    private func widths(_ total: CGFloat, _ n: Int) -> [CGFloat] {
        let w = (0..<n).map { $0 < weights.count && weights[$0] > 0 ? weights[$0] : 1 }
        let sum = w.reduce(0, +)
        let room = max(0, total - spacing * CGFloat(max(0, n - 1)))
        return w.map { room * CGFloat($0 / sum) }
    }

    /// The width side by side needs: each child at least `cell`, by its share.
    func needs(_ n: Int) -> CGFloat {
        let w = (0..<n).map { $0 < weights.count && weights[$0] > 0 ? weights[$0] : 1 }
        guard let least = w.min(), least > 0 else { return 0 }
        let sum = w.reduce(0, +)
        return cell * CGFloat(sum / least) + spacing * CGFloat(max(0, n - 1))
    }

    /// Whether `total` is room enough for the children side by side.
    func sideBySide(_ total: CGFloat, _ n: Int) -> Bool { n <= 1 || total >= needs(n) }

    private func given(_ proposal: ProposedViewSize, _ n: Int) -> CGFloat {
        guard let w = proposal.width, w.isFinite else { return needs(n) }
        return w
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = given(proposal, subviews.count)
        if sideBySide(total, subviews.count) {
            let ws = widths(total, subviews.count)
            let h = zip(subviews, ws).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
            return CGSize(width: total, height: h)
        }
        let hs = subviews.map { $0.sizeThatFits(ProposedViewSize(width: total, height: nil)).height }
        return CGSize(width: total, height: hs.reduce(0, +) + spacing * CGFloat(max(0, hs.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if sideBySide(bounds.width, subviews.count) {
            let ws = widths(bounds.width, subviews.count)
            var x = bounds.minX
            for (view, w) in zip(subviews, ws) {
                view.place(
                    at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                    proposal: ProposedViewSize(width: w, height: top ? nil : bounds.height))
                x += w + spacing
            }
        } else {
            var y = bounds.minY
            for view in subviews {
                let h = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
                view.place(
                    at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: h))
                y += h + spacing
            }
        }
    }
}

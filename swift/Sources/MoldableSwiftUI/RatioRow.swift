import SwiftUI

/// A row's children side by side, as the core's `row-layout` says (the pane's "ratio",
/// "distribute", "align", "gap" and "min"):
///
/// - with no `weights`, each child is as wide as it would like, no room kept for any;
///   children wider together than the row are narrowed in proportion, and where there
///   is room over, `distribute` says where they stand;
/// - with `weights`, the children share the width given, by weight;
/// - with `least`, each child asks for that much: a child a line has no room for goes
///   onto the next line, and the children of a line share it (as the web's row wraps).
///   A row with no `least` is one line, always.
///
/// It decides by the width it is given, not by what its children would like: asked for
/// its size with no width (a scroll view, `ViewThatFits`), it says what side by side
/// needs at the least.
struct RatioRow: Layout {
    enum Distribute: String { case start, center, end, between }

    /// The children's shares of the width, or nil where each is as wide as it would like.
    var weights: [Double]?
    var spacing: CGFloat
    var top: Bool
    /// The least a child is given side by side, where the row says one.
    var least: CGFloat?
    var distribute: Distribute = .start
    /// Whether the children of a line grow from their least by their shares (a `:row`'s
    /// children, as the web's flex cells grow from their basis), rather than share the
    /// whole line by them (the semantic combinators, laid out this port's own way).
    var grows = false

    private func share(_ i: Int) -> Double {
        let given = weights ?? []
        return i < given.count && given[i] > 0 ? given[i] : 1
    }

    private func gaps(_ n: Int) -> CGFloat { spacing * CGFloat(max(0, n - 1)) }

    /// The width one line needs: each child its least. Nothing where the row names none.
    func needs(_ n: Int) -> CGFloat {
        guard let least else { return 0 }
        return least * CGFloat(n) + gaps(n)
    }

    /// Whether `total` is room enough for the children on one line.
    func sideBySide(_ total: CGFloat, _ n: Int) -> Bool { n <= 1 || least == nil || total >= needs(n) }

    /// The lines `n` children make in `total`: on each, as many as have their least.
    func lines(_ total: CGFloat, _ n: Int) -> [Range<Int>] {
        guard n > 0 else { return [] }
        guard let least, least > 0 else { return [0..<n] }
        let per = max(1, Int(((total + spacing) / (least + spacing)).rounded(.down)))
        return stride(from: 0, to: n, by: per).map { $0..<min(n, $0 + per) }
    }

    /// The widths of the children of one `line` in `total`: their shares of it, or what
    /// each would like, narrowed in proportion where together they are too wide.
    func widths(_ total: CGFloat, liking: [CGFloat], line: Range<Int>? = nil) -> [CGFloat] {
        let line = line ?? 0..<liking.count
        let room = max(0, total - gaps(line.count))
        if weights != nil || least != nil {
            let w = line.map(share)
            let sum = w.reduce(0, +)
            if grows, let least {
                // each its least, and what is over shared by the shares
                let over = max(0, room - least * CGFloat(line.count))
                return w.map { least + over * CGFloat($0 / sum) }
            }
            return w.map { room * CGFloat($0 / sum) }
        }
        let liked = Array(liking[line])
        let wanted = liked.reduce(0, +)
        guard wanted > room, wanted > 0 else { return liked }
        return liked.map { $0 * room / wanted }
    }

    /// Where the first child begins and how far apart children stand, given their widths.
    func placing(_ total: CGFloat, widths: [CGFloat]) -> (start: CGFloat, gap: CGFloat) {
        let over = max(0, total - widths.reduce(0, +) - gaps(widths.count))
        switch distribute {
        case .start: return (0, spacing)
        case .center: return (over / 2, spacing)
        case .end: return (over, spacing)
        case .between:
            return widths.count > 1 ? (0, spacing + over / CGFloat(widths.count - 1)) : (0, spacing)
        }
    }

    private func liking(_ subviews: Subviews) -> [CGFloat] {
        // (only a row of children at their own widths asks what they would like)
        guard weights == nil, least == nil else { return subviews.map { _ in 0 } }
        return subviews.map { $0.sizeThatFits(.unspecified).width }
    }

    /// Each line's children with their widths, and the line's height.
    private func laid(_ total: CGFloat, _ subviews: Subviews) -> [(line: Range<Int>, widths: [CGFloat], height: CGFloat)] {
        let liked = liking(subviews)
        return lines(total, subviews.count).map { line in
            let ws = widths(total, liking: liked, line: line)
            let h = zip(line, ws).map { subviews[$0].sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
            return (line, ws, h)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total: CGFloat
        if let w = proposal.width, w.isFinite {
            total = w
        } else {
            total = max(needs(subviews.count), liking(subviews).reduce(0, +) + gaps(subviews.count))
        }
        let all = laid(total, subviews)
        return CGSize(width: total, height: all.map(\.height).reduce(0, +) + gaps(all.count))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let all = laid(bounds.width, subviews)
        var y = bounds.minY
        for (line, ws, height) in all {
            let (start, gap) = placing(bounds.width, widths: ws)
            var x = bounds.minX + start
            // one line may be as tall as the row (a filling stack's); lines of several keep their own
            let tall = all.count == 1 ? bounds.height : height
            for (i, w) in zip(line, ws) {
                subviews[i].place(
                    at: CGPoint(x: x, y: y), anchor: .topLeading,
                    proposal: ProposedViewSize(width: w, height: top ? nil : tall))
                x += w + gap
            }
            y += height + spacing
        }
    }
}

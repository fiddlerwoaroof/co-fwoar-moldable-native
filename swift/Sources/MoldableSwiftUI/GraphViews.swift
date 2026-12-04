import MoldableCore
import SwiftUI

// The views a query's result is drawn in that the browser draws as SVG: a force-directed
// graph and a timeline. The core lays them out (`co.fwoar.moldable.views/view-data`); a
// port only scales and draws, and each object in them is a presentation, with the same
// gestures as anywhere else.

/// A colour as CSS gives it: `#rrggbb` (or `#rgb`); anything else (a variable of the
/// browser's stylesheet) is the accent colour.
func cssColor(_ text: String?) -> Color {
    guard var hex = text, hex.hasPrefix("#") else { return .accentColor }
    hex.removeFirst()
    if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
    guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return .accentColor }
    return Color(
        red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
}

/// What a view cannot draw, said plainly.
private struct Problem: View {
    let text: String
    var body: some View { Text(text).foregroundStyle(.secondary).font(.callout) }
}

/// A force-directed graph, laid out by the core: its edges and nodes drawn to the width
/// it is given (keeping the layout's proportions), each node a presentation — select it,
/// raise its menu, see what it is by the pointer — with its name beside it where the
/// layout says to show one.
struct GraphPane: View {
    let pane: JSON
    let ctx: PaneContext

    private struct Node {
        let item: JSON
        let point: CGPoint
        let r: CGFloat
        let color: Color
        let label: Bool
    }

    var body: some View {
        if let problem = pane["problem"]?.string {
            Problem(text: problem)
        } else if (pane["nodes"]?.array ?? []).isEmpty {
            Problem(text: "no results")
        } else {
            let w = CGFloat(pane["width"]?.number ?? 720), h = CGFloat(pane["height"]?.number ?? 420)
            GeometryReader { geo in
                drawing(fitting: geo.size)
            }
            .aspectRatio(w / max(h, 1), contentMode: .fit)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("graph of \(pane["nodes"]?.array?.count ?? 0) objects")
        }
    }

    /// The nodes placed in `size`: the layout's extent (each disc, and the name beside it
    /// where one is shown) fitted to it, centred — a small graph drawn larger (up to 2.5
    /// times), never so small that a disc is lost.
    private func nodes(fitting size: CGSize) -> [Node] {
        let raw = pane["nodes"]?.array ?? []
        let pts = raw.map { CGPoint(x: CGFloat($0["x"]?.number ?? 0), y: CGFloat($0["y"]?.number ?? 0)) }
        let rs = raw.map { CGFloat($0["r"]?.number ?? 4) }
        var box = CGRect.null
        for (i, p) in pts.enumerated() {
            let right = raw[i]["label"]?.bool == true ? GraphNode.labelWidth * 0.6 : rs[i]
            box = box.union(CGRect(x: p.x - rs[i], y: p.y - rs[i] - 6, width: rs[i] + right, height: rs[i] * 2 + 12))
        }
        let pad: CGFloat = 12
        let k = min((size.width - pad * 2) / max(box.width, 1), (size.height - pad * 2) / max(box.height, 1), 2.5)
        let dx = (size.width - box.width * k) / 2 - box.minX * k
        let dy = (size.height - box.height * k) / 2 - box.minY * k
        return raw.enumerated().map { i, n in
            Node(
                item: n["item"] ?? .null,
                point: CGPoint(x: pts[i].x * k + dx, y: pts[i].y * k + dy),
                r: max(rs[i] * min(max(k, 0.6), 1.6), 3),
                color: cssColor(n["color"]?.string),
                label: n["label"]?.bool == true)
        }
    }

    private func drawing(fitting size: CGSize) -> some View {
        let ns = nodes(fitting: size)
        let edges = (pane["edges"]?.array ?? []).compactMap { e -> (Int, Int)? in
            guard let s = e["s"]?.number, let t = e["t"]?.number, ns.indices.contains(Int(s)), ns.indices.contains(Int(t))
            else { return nil }
            return (Int(s), Int(t))
        }
        return ZStack(alignment: .topLeading) {
            Canvas { gc, _ in
                for (s, t) in edges {
                    let a = ns[s].point, b = ns[t].point
                    let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 1)
                    let end = CGPoint(x: b.x - dx / len * (ns[t].r + 1), y: b.y - dy / len * (ns[t].r + 1))
                    var line = Path()
                    line.move(to: a)
                    line.addLine(to: end)
                    gc.stroke(line, with: .color(.secondary.opacity(0.45)), lineWidth: 1)
                    // the arrowhead: which way the edge goes
                    let ux = dx / len, uy = dy / len
                    var head = Path()
                    head.move(to: end)
                    head.addLine(to: CGPoint(x: end.x - ux * 6 - uy * 3, y: end.y - uy * 6 + ux * 3))
                    head.addLine(to: CGPoint(x: end.x - ux * 6 + uy * 3, y: end.y - uy * 6 - ux * 3))
                    head.closeSubpath()
                    gc.fill(head, with: .color(.secondary.opacity(0.6)))
                }
                for n in ns {
                    let disc = Path(ellipseIn: CGRect(x: n.point.x - n.r, y: n.point.y - n.r, width: n.r * 2, height: n.r * 2))
                    gc.fill(disc, with: .color(n.item["missing"]?.bool == true ? .secondary.opacity(0.4) : n.color))
                    gc.stroke(disc, with: .color(.primary.opacity(0.25)), lineWidth: 0.5)
                }
            }
            .accessibilityHidden(true)
            ForEach(Array(ns.enumerated()), id: \.offset) { _, n in
                GraphNode(item: n.item, point: n.point, r: n.r, label: n.label, ctx: ctx)
            }
        }
    }
}

/// A node's target: a disc a pointer or a finger hits (at least the size the platform
/// wants), and its name to the right of it where it is shown.
private struct GraphNode: View {
    static let labelWidth: CGFloat = 180
    let item: JSON
    let point: CGPoint
    let r: CGFloat
    let label: Bool
    let ctx: PaneContext

    var body: some View {
        let target = max(r * 2, 22)
        let width = label ? Self.labelWidth : target
        HStack(spacing: 2) {
            Color.clear.frame(width: target, height: target).contentShape(Circle())
            if label {
                Text(item.presentationTitle).font(.caption2).foregroundStyle(.primary).lineLimit(1)
                    // a backing, so an edge passing under a name does not strike it through
                    .padding(.horizontal, 2)
                    .background(RoundedRectangle(cornerRadius: 3).fill(.background.opacity(0.75)))
                    .frame(width: Self.labelWidth - target - 2, alignment: .leading)
            }
        }
        .frame(width: width, alignment: .leading)
        .presenting(item, ctx: ctx)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.presentationTitle)
        // the disc's centre on the node's point, its name running on to the right
        .position(x: point.x - target / 2 + width / 2, y: point.y)
    }
}

/// A timeline: a row per object — its name, a presentation, and its span as a bar on
/// one axis of years, marked above with the core's ticks; a single year is a point.
struct TimelinePane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var row: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var nameWidth: CGFloat = 200

    var body: some View {
        if let problem = pane["problem"]?.string {
            Problem(text: problem)
        } else {
            let items = pane["items"]?.array ?? []
            let lo = pane["lo"]?.number ?? 0, hi = pane["hi"]?.number ?? 1
            let ticks = pane["ticks"]?.array ?? []
            if items.isEmpty {
                Problem(text: "no results")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Color.clear.frame(width: nameWidth, height: 1)
                        Track(lo: lo, hi: hi) { x in
                            ForEach(Array(ticks.enumerated()), id: \.offset) { _, t in
                                Text(t["text"]?.string ?? "").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    .fixedSize()
                                    .position(x: x(t["year"]?.number ?? lo), y: 8)
                            }
                        }
                        .frame(height: 16)
                    }
                    ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                        TimelineRow(item: it, lo: lo, hi: hi, ticks: ticks, nameWidth: nameWidth, ctx: ctx)
                            .frame(minHeight: row)
                    }
                }
            }
        }
    }
}

/// The axis a timeline's rows share: what is drawn in it is placed by year.
private struct Track<Content: View>: View {
    let lo: Double
    let hi: Double
    @ViewBuilder let content: (_ x: @escaping (Double) -> CGFloat) -> Content

    var body: some View {
        GeometryReader { geo in
            // inset, so the first and last years' labels stay inside
            let inset: CGFloat = 18
            let w = max(geo.size.width - inset * 2, 1)
            let x = { (year: Double) -> CGFloat in inset + CGFloat((year - lo) / max(hi - lo, 1)) * w }
            ZStack(alignment: .topLeading) { content(x) }
        }
    }
}

private struct TimelineRow: View {
    let item: JSON
    let lo: Double
    let hi: Double
    let ticks: [JSON]
    let nameWidth: CGFloat
    let ctx: PaneContext

    var body: some View {
        let start = item["start"]?.number ?? lo, end = item["end"]?.number ?? start
        let object = item["item"] ?? .null
        let span = item["span"]?.string ?? ""
        HStack(spacing: 8) {
            PresentationView(object, ctx: ctx)
                .lineLimit(1).truncationMode(.tail)
                .frame(width: nameWidth, alignment: .trailing)
            Track(lo: lo, hi: hi) { x in
                ForEach(Array(ticks.enumerated()), id: \.offset) { _, t in
                    Rectangle().fill(.quaternary).frame(width: 1)
                        .position(x: x(t["year"]?.number ?? lo), y: 12).frame(height: 24)
                }
                let x0 = x(start), x1 = max(x(end), x0 + 4)
                RoundedRectangle(cornerRadius: 2)
                    .fill(start == end ? Color.accentColor.opacity(0.9) : Color.accentColor.opacity(0.7))
                    .frame(width: x1 - x0, height: 12)
                    .position(x: (x0 + x1) / 2, y: 12)
                    .presenting(object, ctx: ctx)
                    .help("\(object.presentationTitle) · \(span)")
                    .accessibilityHidden(true)
            }
            .frame(height: 24)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(span)
    }
}

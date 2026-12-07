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

    struct PlacedNode {
        let item: JSON
        let point: CGPoint
        let r: CGFloat
        let color: Color
        let label: Bool
        let labelWidth: CGFloat
    }

    #if os(iOS)
    static let platformMinTarget: CGFloat = 44
    #else
    static let platformMinTarget: CGFloat = 22
    #endif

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

    /// The nodes placed in `size`: discs and optional labels scaled and positioned so
    /// every disc and label stays inside `size` and meets `minTarget`.
    static func placeNodes(
        raw: [JSON],
        fitting size: CGSize,
        minTarget: CGFloat = platformMinTarget
    ) -> [PlacedNode] {
        guard !raw.isEmpty else { return [] }
        let pts = raw.map { CGPoint(x: CGFloat($0["x"]?.number ?? 0), y: CGFloat($0["y"]?.number ?? 0)) }
        let rs = raw.map { CGFloat($0["r"]?.number ?? 4) }
        let pad: CGFloat = 12
        let availW = max(size.width - pad * 2, 1)
        let availH = max(size.height - pad * 2, 1)
        let labelCap = min(GraphNode.labelWidth, max(72, floor(size.width * 0.34)))

        var yBox = CGRect.null
        var xRawMin = CGFloat.greatestFiniteMagnitude
        var xRawMax = -CGFloat.greatestFiniteMagnitude
        for (i, p) in pts.enumerated() {
            xRawMin = min(xRawMin, p.x)
            xRawMax = max(xRawMax, p.x)
            yBox = yBox.union(CGRect(x: p.x - rs[i], y: p.y - rs[i] - 6, width: rs[i] * 2, height: rs[i] * 2 + 12))
        }
        let yScale = availH / max(yBox.height, 1)
        var k = min(availW / max(xRawMax - xRawMin, 1), yScale, 2.5)
        let rawXSpan = xRawMax - xRawMin

        func screenXBounds(scale: CGFloat) -> (minX: CGFloat, maxX: CGFloat) {
            var lo = CGFloat.greatestFiniteMagnitude
            var hi = -CGFloat.greatestFiniteMagnitude
            let rScale = min(max(scale, 0.6), 1.6)
            for i in raw.indices {
                let r = max(rs[i] * rScale, 3)
                let x = pts[i].x * scale
                let right = raw[i]["label"]?.bool == true ? r + 4 + labelCap : r
                lo = min(lo, x - r)
                hi = max(hi, x + right)
            }
            return (lo, hi)
        }

        for _ in 0..<4 {
            let bounds = screenXBounds(scale: k)
            let span = bounds.maxX - bounds.minX
            if span <= availW || rawXSpan <= 1e-6 { break }
            let posSpan = max(rawXSpan * k, 1)
            k = max(0.05, k * max(0.05, (posSpan - (span - availW)) / posSpan))
        }

        let xBounds = screenXBounds(scale: k)
        let xSpan = xBounds.maxX - xBounds.minX
        let dx = pad + max(0, (availW - xSpan) / 2) - xBounds.minX
        let dy = (size.height - yBox.height * k) / 2 - yBox.minY * k
        let rScale = min(max(k, 0.6), 1.6)

        return raw.enumerated().map { i, n in
            let r = max(rs[i] * rScale, 3)
            let x = pts[i].x * k + dx
            let hasLabel = n["label"]?.bool == true
            let lw = hasLabel ? max(0, min(labelCap, size.width - pad - (x + r + 4))) : 0
            return PlacedNode(
                item: n["item"] ?? .null,
                point: CGPoint(x: x, y: pts[i].y * k + dy),
                r: r,
                color: cssColor(n["color"]?.string),
                label: hasLabel && lw > 8,
                labelWidth: lw
            )
        }
    }

    private func drawing(fitting size: CGSize) -> some View {
        let ns = Self.placeNodes(raw: pane["nodes"]?.array ?? [], fitting: size)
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
                GraphNode(node: n, ctx: ctx)
            }
        }
    }
}

/// A node's target: a disc a pointer or a finger hits (at least 44pt on iOS),
/// and its name beside the visual disc where shown.
private struct GraphNode: View {
    static let labelWidth: CGFloat = 180
    let node: GraphPane.PlacedNode
    let ctx: PaneContext

    var body: some View {
        let target = max(node.r * 2, GraphPane.platformMinTarget)
        let labelOffset = target / 2 + node.r + 4
        let width = node.label ? max(target, labelOffset + node.labelWidth) : target
        ZStack(alignment: .leading) {
            Color.clear
                .frame(width: target, height: target)
                .contentShape(Circle())
            if node.label {
                Text(node.item.presentationTitle).font(.caption2).foregroundStyle(.primary).lineLimit(1)
                    // a backing, so an edge passing under a name does not strike it through
                    .padding(.horizontal, 2)
                    .background(RoundedRectangle(cornerRadius: 3).fill(.background.opacity(0.75)))
                    .frame(width: node.labelWidth, alignment: .leading)
                    .padding(.leading, labelOffset)
            }
        }
        .frame(width: width, height: target, alignment: .leading)
        .contentShape(Rectangle())
        .presenting(node.item, ctx: ctx)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.item.presentationTitle)
        // the target's centre on the node's point, its name running beside the disc
        .position(x: node.point.x - target / 2 + width / 2, y: node.point.y)
    }
}

/// Container-responsive timeline arrangement: stacks row title over the full-width
/// year track when the box is too narrow (phones, AX sizes) so the track keeps room.
enum TimelineLayout: Equatable {
    case inline(nameWidth: CGFloat)
    case stacked

    static func fit(boxWidth: CGFloat, scaledNameWidth: CGFloat) -> TimelineLayout {
        if boxWidth < 420 || scaledNameWidth > boxWidth * 0.44 {
            return .stacked
        }
        return .inline(nameWidth: min(scaledNameWidth, floor(boxWidth * 0.42)))
    }
}

/// A timeline: a row per object — its name, a presentation, and its span as a bar on
/// one axis of years, marked above with the core's ticks; a single year is a point.
struct TimelinePane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var row: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var nameWidth: CGFloat = 170
    @State private var boxWidth: CGFloat = 600

    var body: some View {
        let layout = TimelineLayout.fit(boxWidth: boxWidth, scaledNameWidth: nameWidth)
        Group {
            if let problem = pane["problem"]?.string {
                Problem(text: problem)
            } else {
                let items = pane["items"]?.array ?? []
                let lo = pane["lo"]?.number ?? 0, hi = pane["hi"]?.number ?? 1
                let ticks = pane["ticks"]?.array ?? []
                if items.isEmpty {
                    Problem(text: "no results")
                } else {
                    VStack(alignment: .leading, spacing: layout == .stacked ? 6 : 0) {
                        HStack(spacing: 8) {
                            if case .inline(let inlineWidth) = layout {
                                Color.clear.frame(width: inlineWidth, height: 1)
                            }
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
                            TimelineRow(item: it, lo: lo, hi: hi, ticks: ticks, layout: layout, ctx: ctx)
                                .frame(minHeight: row)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width in
            if width > 0 { boxWidth = width }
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
    let layout: TimelineLayout
    let ctx: PaneContext

    var body: some View {
        let start = item["start"]?.number ?? lo, end = item["end"]?.number ?? start
        let object = item["item"] ?? .null
        let span = item["span"]?.string ?? ""
        let track = Track(lo: lo, hi: hi) { x in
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

        Group {
            switch layout {
            case .inline(let inlineWidth):
                HStack(spacing: 8) {
                    PresentationView(object, ctx: ctx, alignment: .trailing)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(width: inlineWidth, alignment: .trailing)
                    track
                }
            case .stacked:
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        PresentationView(object, ctx: ctx, alignment: .leading)
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        if !span.isEmpty {
                            Text(span).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    track
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(span)
    }
}

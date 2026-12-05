import CoreGraphics
import CoreText
import Foundation

// MathML — presentation markup, as KaTeX writes it — laid out natively with Core Text
// and drawn into an image: a formula in a run of text (an `InlineFigure`, on the
// text's baseline, in its colour) or displayed on a line of its own. The layout is
// TeX's, simplified: rows with the spacing of their operators, scripts, fractions on
// the math axis, radicals, things set over and under, fences that stretch, tables.
// An element it does not know is laid out as a row of its children.
//
// The type is the platform's: STIX Two where the system has it (macOS), else Times
// New Roman, with Core Text's fallback for a symbol a face lacks. No face is shipped.

/// An element of MathML, as parsed.
final class MathNode {
    let tag: String
    let attrs: [String: String]
    var children: [MathNode] = []
    var text = ""

    init(tag: String, attrs: [String: String]) {
        self.tag = tag
        self.attrs = attrs
    }

    /// The first element named `tag`, this one or below.
    func find(_ tag: String) -> MathNode? {
        if self.tag == tag { return self }
        for child in children { if let found = child.find(tag) { return found } }
        return nil
    }

    /// What the element says, its spaces trimmed (KaTeX writes none that matter).
    var content: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Markup (KaTeX's: the `<math>` in a span) -> its `<math>` element, or nil where there
/// is none (an error KaTeX drew as text).
final class MathParser: NSObject, XMLParserDelegate {
    private var stack = [MathNode(tag: "#document", attrs: [:])]

    static func parse(_ markup: String) -> MathNode? {
        let parser = XMLParser(data: Data(markup.utf8))
        let delegate = MathParser()
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        return delegate.stack.first?.find("math")
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        let node = MathNode(tag: name, attrs: attributes)
        stack.last?.children.append(node)
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if stack.count > 1 { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
}

/// A laid-out piece: its advance, its height above the baseline and depth below, the
/// lowest point its ink reaches (an accent's is above the baseline), how far an italic
/// letter's lean adds to its advance (a superscript clears it, a subscript tucks under
/// it), and how it draws with its baseline's left end at a point (y upward).
struct MathBox {
    var width: CGFloat
    var ascent: CGFloat
    var descent: CGFloat
    var low: CGFloat
    var lean: CGFloat = 0
    var draw: (CGContext, CGFloat, CGFloat) -> Void

    init(
        width: CGFloat, ascent: CGFloat, descent: CGFloat, low: CGFloat? = nil, lean: CGFloat = 0,
        draw: @escaping (CGContext, CGFloat, CGFloat) -> Void
    ) {
        self.width = width
        self.ascent = ascent
        self.descent = descent
        self.low = low ?? -descent
        self.lean = lean
        self.draw = draw
    }

    static let empty = MathBox(width: 0, ascent: 0, descent: 0) { _, _, _ in }
}

/// The style a part is set in: its size, whether displayed, how deep in scripts.
struct MathStyle {
    var base: CGFloat
    var display: Bool
    var level: Int

    var size: CGFloat { base * (level == 0 ? 1 : level == 1 ? 0.71 : 0.55) }
    /// Scripts' style: a level deeper, never displayed.
    var script: MathStyle { MathStyle(base: base, display: false, level: min(level + 1, 2)) }
    /// A fraction's parts: text style under a displayed one, else a level deeper.
    var fraction: MathStyle { display ? MathStyle(base: base, display: false, level: level) : script }
}

enum MathFonts {
    static let family: String = {
        for name in ["STIX Two Text", "Times New Roman"] {
            let font = CTFontCreateWithName(name as CFString, 12, nil)
            if (CTFontCopyFamilyName(font) as String) == name { return name }
        }
        return "Times New Roman"
    }()

    static func font(_ size: CGFloat, italic: Bool = false, bold: Bool = false) -> CTFont {
        let base = CTFontCreateWithName(family as CFString, size, nil)
        var traits: CTFontSymbolicTraits = []
        if italic { traits.insert(.traitItalic) }
        if bold { traits.insert(.traitBold) }
        guard !traits.isEmpty else { return base }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits) ?? base
    }
}

/// The layout of a `<math>` element.
enum MathLayout {
    static let binary: Set<String> = ["+", "−", "-", "±", "∓", "×", "÷", "·", "⋅", "∘", "∗", "∧", "∨", "∩", "∪", "⊕", "⊗", "∖"]
    static let relations: Set<String> = [
        "=", "≠", "<", ">", "≤", "≥", "≈", "≡", "∼", "≃", "≅", "∈", "∉", "⊂", "⊆", "⊃", "⊇", "→", "←", "↔", "⇒", "⇐", "⇔",
        "↦", "⊢", "⊨", "≔", ":", "≺", "≻", "∝", "⊥", "∣", "⟶", "⟹", "⟼", "≪", "≫", "⊑", "⊒", "≐",
    ]
    static let large: [String: (inline: CGFloat, display: CGFloat)] = [
        "∑": (1.15, 1.5), "∏": (1.15, 1.5), "⋃": (1.15, 1.5), "⋂": (1.15, 1.5), "⨁": (1.15, 1.5),
        "∫": (1.3, 1.9), "∮": (1.3, 1.9), "∬": (1.3, 1.9),
    ]
    /// Accents KaTeX writes as combining marks, as the mark drawn alone.
    static let accents: [String: String] = ["⃗": "→", "̂": "^", "̃": "~", "̇": "˙", "̄": "¯"]

    static func box(_ node: MathNode, _ st: MathStyle) -> MathBox {
        switch node.tag {
        case "math":
            return row(node.children, MathStyle(base: st.base, display: node.attrs["display"] == "block", level: 0))
        case "semantics":
            return node.children.first.map { box($0, st) } ?? .empty
        case "annotation", "annotation-xml":
            return .empty
        case "mi":
            let variant = node.attrs["mathvariant"]
            let italic = variant == nil ? node.content.unicodeScalars.count == 1 : variant?.contains("italic") == true
            return text(node.content, st, italic: italic, bold: variant?.hasPrefix("bold") == true)
        case "mn", "mtext", "ms":
            return text(node.tag == "mtext" ? node.text : node.content, st, bold: node.attrs["mathvariant"]?.hasPrefix("bold") == true)
        case "mo":
            return operatorBox(node, st)
        case "mspace":
            return MathBox(width: length(node.attrs["width"], st) ?? 0, ascent: 0, descent: 0) { _, _, _ in }
        case "mstyle":
            var inner = st
            if let display = node.attrs["displaystyle"] { inner.display = display == "true" }
            if let level = node.attrs["scriptlevel"].flatMap(Int.init) { inner.level = min(max(level, 0), 2) }
            return row(node.children, inner)
        case "mphantom":
            let b = row(node.children, st)
            return MathBox(width: b.width, ascent: b.ascent, descent: b.descent) { _, _, _ in }
        case "msub", "msup", "msubsup":
            return scripts(node, st)
        case "mfrac":
            return fraction(node, st)
        case "msqrt":
            return radical(row(node.children, st), index: nil, st)
        case "mroot":
            let index = node.children.count > 1 ? box(node.children[1], st.script.script) : nil
            return radical(node.children.first.map { box($0, st) } ?? .empty, index: index, st)
        case "mover", "munder", "munderover":
            return limits(node, st)
        case "mtable":
            return MathTable.box(node, st)
        default:
            return node.children.isEmpty && !node.content.isEmpty ? text(node.content, st) : row(node.children, st)
        }
    }

    /// A run of text in the style's size.
    static func text(_ s: String, _ st: MathStyle, italic: Bool = false, bold: Bool = false, scale: CGFloat = 1) -> MathBox {
        guard !s.isEmpty else { return .empty }
        let font = MathFonts.font(st.size * scale, italic: italic, bold: bold)
        let attributed = NSAttributedString(
            string: s,
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let ink = CTLineGetImageBounds(line, nil)
        let ascent = max(ink.maxY, CTFontGetXHeight(font))
        // an italic letter leans past its advance (an f most): room for its ink
        let lean = italic ? max(ink.maxX - width, 0) + st.size * 0.03 : 0
        return MathBox(width: width + lean, ascent: ascent, descent: max(-ink.minY, 0), low: ink.minY, lean: lean) { ctx, x, y in
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
        }
    }

    /// An `em`/`px` length in the style's size.
    static func length(_ value: String?, _ st: MathStyle) -> CGFloat? {
        guard let value else { return nil }
        if value.hasSuffix("em"), let n = Double(value.dropLast(2)) { return CGFloat(n) * st.size }
        if value.hasSuffix("px"), let n = Double(value.dropLast(2)) { return CGFloat(n) }
        return Double(value).map { CGFloat($0) * st.size }
    }

    static func axis(_ st: MathStyle) -> CGFloat { st.size * 0.25 }

    /// A box moved up by `dy`.
    static func raised(_ b: MathBox, by dy: CGFloat) -> MathBox {
        MathBox(width: b.width, ascent: b.ascent + dy, descent: b.descent - dy, low: b.low + dy) { ctx, x, y in b.draw(ctx, x, y + dy) }
    }

    static func operatorBox(_ node: MathNode, _ st: MathStyle) -> MathBox {
        let s = accents[node.content] ?? node.content
        guard let scale = large[s] else {
            if s == "\u{2061}" || s == "\u{2062}" || s == "\u{2063}" { return .empty }
            return text(s, st)
        }
        let b = text(s, st, italic: s.hasPrefix("∫"), scale: st.display ? scale.display : scale.inline)
        // a large operator sits centred on the axis
        return raised(b, by: axis(st) - (b.ascent - b.descent) / 2)
    }

    /// The space an operator has on its left and right, by what it is (an explicit
    /// `lspace`/`rspace` decides); none where it begins a row (a sign) or in a script.
    static func spacing(_ node: MathNode, _ st: MathStyle, first: Bool) -> (CGFloat, CGFloat) {
        let em = st.size
        let explicit = (length(node.attrs["lspace"], st), length(node.attrs["rspace"], st))
        if let l = explicit.0, let r = explicit.1 { return (l, r) }
        let s = node.content
        var space: (CGFloat, CGFloat) = (0, 0)
        if node.attrs["separator"] == "true" || s == "," || s == ";" {
            space = (0, em * 0.17)
        } else if st.level > 0 {
            space = (0, 0)
        } else if relations.contains(s) {
            space = (em * 0.28, em * 0.28)
        } else if binary.contains(s) {
            space = first ? (0, 0) : (em * 0.22, em * 0.22)
        } else if large[s] != nil {
            space = (em * 0.1, em * 0.17)
        }
        return (explicit.0 ?? space.0, explicit.1 ?? space.1)
    }

    /// Whether an operator stretches to its row (`\left( … \right)`, a fence of a size).
    static func stretches(_ node: MathNode) -> Bool {
        node.tag == "mo" && node.attrs["stretchy"] != "false"
            && (node.attrs["fence"] == "true" || node.attrs["stretchy"] == "true" || node.attrs["minsize"] != nil)
    }

    static func row(_ nodes: [MathNode], _ st: MathStyle) -> MathBox {
        let kids = nodes.filter { $0.tag != "annotation" }
        var boxes = kids.map { stretches($0) ? nil : box($0, st) }
        let ascent = boxes.compactMap { $0?.ascent }.max() ?? st.size * 0.7
        let descent = boxes.compactMap { $0?.descent }.max() ?? st.size * 0.2
        for (i, node) in kids.enumerated() where boxes[i] == nil {
            boxes[i] = stretched(
                text(node.content, st), height: max(2 * max(ascent - axis(st), descent + axis(st)), length(node.attrs["minsize"], st) ?? 0),
                st)
        }
        var placed: [(CGFloat, MathBox)] = []
        var x: CGFloat = 0
        var trailing: CGFloat = 0
        for (i, node) in kids.enumerated() {
            guard let b = boxes[i] else { continue }
            let (l, r) = node.tag == "mo" ? spacing(node, st, first: placed.isEmpty) : (0, 0)
            x += l
            placed.append((x, b))
            x += b.width + r
            trailing = r
        }
        // a row that ends in an italic letter leans as the letter does (a script on it)
        return MathBox(
            width: x, ascent: placed.map(\.1.ascent).max() ?? 0, descent: placed.map(\.1.descent).max() ?? 0,
            low: placed.map(\.1.low).min() ?? 0, lean: trailing == 0 ? placed.last?.1.lean ?? 0 : 0
        ) { ctx, ox, oy in
            for (dx, b) in placed { b.draw(ctx, ox + dx, oy) }
        }
    }

    /// A glyph stretched upright to a height, centred on the axis.
    static func stretched(_ g: MathBox, height: CGFloat, _ st: MathStyle) -> MathBox {
        let own = g.ascent + g.descent
        guard own > 0, height > own * 1.1 else { return g }
        let factor = height / own
        let middle = (g.ascent - g.descent) / 2
        let a = axis(st)
        // a tall fence stands a little apart from what it encloses and what is beside it
        let pad = st.size * 0.06
        return MathBox(width: g.width + 2 * pad, ascent: a + height / 2, descent: height / 2 - a) { ctx, x, y in
            ctx.saveGState()
            ctx.translateBy(x: x + pad, y: y + a)
            ctx.scaleBy(x: 1, y: factor)
            ctx.translateBy(x: 0, y: -middle)
            g.draw(ctx, 0, 0)
            ctx.restoreGState()
        }
    }

}

/// The constructions: scripts, fractions, radicals, things over and under.
extension MathLayout {
    static func scripts(_ node: MathNode, _ st: MathStyle) -> MathBox {
        let parts = node.children
        let base = parts.first.map { box($0, st) } ?? .empty
        let em = st.size
        let sub = node.tag != "msup" && parts.count > 1 ? box(parts[1], st.script) : nil
        let sup =
            node.tag == "msup"
            ? (parts.count > 1 ? box(parts[1], st.script) : nil)
            : (node.tag == "msubsup" && parts.count > 2 ? box(parts[2], st.script) : nil)
        var supShift = max(em * 0.36, base.ascent - em * 0.25)
        var subShift = max(em * 0.2, base.descent + em * 0.08)
        if let sup, let sub {
            let gap = (supShift - sup.descent) - (sub.ascent - subShift)
            if gap < em * 0.18 { subShift += em * 0.18 - gap }
        } else if let sup {
            supShift = max(supShift, sup.descent + em * 0.2)
        }
        let kern = em * 0.03
        let subAt = base.width - base.lean + kern
        let width = max(base.width + kern + (sup?.width ?? 0), subAt + (sub?.width ?? 0)) + em * 0.04
        let ascent = max(base.ascent, sup.map { supShift + $0.ascent } ?? 0, sub.map { $0.ascent - subShift } ?? 0)
        let descent = max(base.descent, sub.map { subShift + $0.descent } ?? 0)
        let low = min(base.low, sub.map { -subShift + $0.low } ?? 0)
        return MathBox(width: width, ascent: ascent, descent: descent, low: low) { ctx, x, y in
            base.draw(ctx, x, y)
            sup?.draw(ctx, x + base.width + kern, y + supShift)
            sub?.draw(ctx, x + subAt, y - subShift)
        }
    }

    static func fraction(_ node: MathNode, _ st: MathStyle) -> MathBox {
        let inner = st.fraction
        let num = node.children.first.map { box($0, inner) } ?? .empty
        let den = node.children.count > 1 ? box(node.children[1], inner) : .empty
        let em = st.size
        let thickness = node.attrs["linethickness"].flatMap { length($0, st) } ?? max(em * 0.055, 0.6)
        let a = axis(st)
        let gap = em * (st.display ? 0.2 : 0.12)
        let numBase = a + thickness / 2 + gap + num.descent
        let denBase = a - thickness / 2 - gap - den.ascent
        let pad = em * 0.1
        let width = max(num.width, den.width) + 2 * pad
        return MathBox(width: width, ascent: numBase + num.ascent, descent: max(0, -denBase + den.descent)) { ctx, x, y in
            num.draw(ctx, x + (width - num.width) / 2, y + numBase)
            den.draw(ctx, x + (width - den.width) / 2, y + denBase)
            if thickness > 0 { ctx.fill(CGRect(x: x + pad * 0.5, y: y + a - thickness / 2, width: width - pad, height: thickness)) }
        }
    }

    static func radical(_ body: MathBox, index: MathBox?, _ st: MathStyle) -> MathBox {
        let em = st.size
        let rule = max(em * 0.055, 0.6)
        let gap = em * (st.display ? 0.18 : 0.1)
        let top = body.ascent + gap + rule
        let bottom = body.descent + em * 0.06
        let sign = em * 0.55
        let tick = -bottom + (top + bottom) * 0.45
        let lead = max(0, (index?.width ?? 0) - sign * 0.45)
        let width = lead + sign + body.width + em * 0.1
        let ascent = max(top, index.map { tick + em * 0.12 + $0.descent + $0.ascent } ?? 0)
        return MathBox(width: width, ascent: ascent, descent: bottom) { ctx, x, y in
            let ox = x + lead
            ctx.saveGState()
            ctx.setLineWidth(rule)
            ctx.setLineJoin(.miter)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: ox, y: y + tick - em * 0.03))
            ctx.addLine(to: CGPoint(x: ox + sign * 0.2, y: y + tick + em * 0.02))
            ctx.addLine(to: CGPoint(x: ox + sign * 0.5, y: y - bottom))
            ctx.addLine(to: CGPoint(x: ox + sign, y: y + top - rule / 2))
            ctx.addLine(to: CGPoint(x: ox + sign + body.width + em * 0.08, y: y + top - rule / 2))
            ctx.strokePath()
            ctx.restoreGState()
            index?.draw(ctx, x + max(0, sign * 0.45 - (index?.width ?? 0)), y + tick + em * 0.12 + (index?.descent ?? 0))
            body.draw(ctx, ox + sign + em * 0.02, y)
        }
    }

    /// A stretchy mark over or under a width (a bar, an arrow, a brace): drawn to fit.
    static func spanning(_ node: MathNode, width: CGFloat, _ st: MathStyle) -> MathBox? {
        let s = accents[node.content] ?? node.content
        guard node.tag == "mo", node.attrs["stretchy"] == "true" || ["‾", "¯", "_", "→", "←"].contains(s) else { return nil }
        let rule = max(st.size * 0.055, 0.6)
        guard ["‾", "¯", "_", "ˉ"].contains(s) else {
            guard s == "→" || s == "←" else { return nil }
            let head = st.size * 0.18
            return MathBox(width: width, ascent: head, descent: head) { ctx, x, y in
                let (from, to) = s == "→" ? (x, x + width) : (x + width, x)
                let back = s == "→" ? -head : head
                ctx.saveGState()
                ctx.setLineWidth(rule)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: from, y: y))
                ctx.addLine(to: CGPoint(x: to, y: y))
                ctx.move(to: CGPoint(x: to + back, y: y + head * 0.7))
                ctx.addLine(to: CGPoint(x: to, y: y))
                ctx.addLine(to: CGPoint(x: to + back, y: y - head * 0.7))
                ctx.strokePath()
                ctx.restoreGState()
            }
        }
        return MathBox(width: width, ascent: rule, descent: 0, low: 0) { ctx, x, y in
            ctx.fill(CGRect(x: x, y: y, width: width, height: rule))
        }
    }

    static func limits(_ node: MathNode, _ st: MathStyle) -> MathBox {
        let parts = node.children
        let base = parts.first.map { box($0, st) } ?? .empty
        let accent = node.attrs["accent"] == "true"
        let overNode = node.tag == "mover" ? parts.dropFirst().first : (node.tag == "munderover" ? parts.dropFirst(2).first : nil)
        let underNode = node.tag == "munder" || node.tag == "munderover" ? parts.dropFirst().first : nil
        let em = st.size
        let over = overNode.map { spanning($0, width: base.width, st) ?? box($0, accent ? st : st.script) }
        let under = underNode.map { spanning($0, width: base.width, st) ?? box($0, node.attrs["accentunder"] == "true" ? st : st.script) }
        let gap = em * (accent ? 0.06 : 0.12)
        let overBase = over.map { base.ascent + gap - $0.low } ?? 0
        let underBase = under.map { -(base.descent + gap + $0.ascent) } ?? 0
        let width = max(base.width, over?.width ?? 0, under?.width ?? 0)
        return MathBox(
            width: width, ascent: max(base.ascent, over.map { overBase + $0.ascent } ?? 0),
            descent: max(base.descent, under.map { -underBase + $0.descent } ?? 0)
        ) { ctx, x, y in
            base.draw(ctx, x + (width - base.width) / 2, y)
            if let over { over.draw(ctx, x + (width - over.width) / 2, y + overBase) }
            if let under { under.draw(ctx, x + (width - under.width) / 2, y + underBase) }
        }
    }
}

/// `<mtable>`: rows of cells, its columns aligned as it says, centred on the axis.
enum MathTable {
    static func box(_ node: MathNode, _ st: MathStyle) -> MathBox {
        let rows = node.children.filter { $0.tag == "mtr" || $0.tag == "mlabeledtr" }
        let cells = rows.map { row in row.children.filter { $0.tag == "mtd" }.map { MathLayout.row($0.children, st) } }
        let columns = cells.map(\.count).max() ?? 0
        guard columns > 0 else { return .empty }
        let widths = (0..<columns).map { c in cells.map { c < $0.count ? $0[c].width : 0 }.max() ?? 0 }
        let aligns = (node.attrs["columnalign"] ?? "center").split(separator: " ").map(String.init)
        let colGap = MathLayout.length(node.attrs["columnspacing"]?.split(separator: " ").first.map(String.init), st) ?? st.size * 0.8
        let rowGap = MathLayout.length(node.attrs["rowspacing"]?.split(separator: " ").first.map(String.init), st) ?? st.size * 0.3
        let heights = cells.map { r in (r.map(\.ascent).max() ?? 0, r.map(\.descent).max() ?? 0) }
        let total = heights.reduce(0) { $0 + $1.0 + $1.1 } + rowGap * CGFloat(max(rows.count - 1, 0))
        let top = MathLayout.axis(st) + total / 2
        let width = widths.reduce(0, +) + colGap * CGFloat(columns - 1)
        return MathBox(width: width, ascent: top, descent: total - top) { ctx, x, y in
            var lineTop = y + top
            for (r, cellsOfRow) in cells.enumerated() {
                let baseline = lineTop - heights[r].0
                var cx = x
                for (c, cell) in cellsOfRow.enumerated() {
                    let align = aligns.isEmpty ? "center" : aligns[min(c, aligns.count - 1)]
                    let slack = widths[c] - cell.width
                    cell.draw(ctx, cx + (align == "left" ? 0 : align == "right" ? slack : slack / 2), baseline)
                    cx += widths[c] + colGap
                }
                lineTop -= heights[r].0 + heights[r].1 + rowGap
            }
        }
    }
}

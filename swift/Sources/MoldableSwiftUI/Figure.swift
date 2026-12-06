import CoreGraphics
import SwiftUI

/// A figure set in a run of text — a formula, as `MathFigure` draws one: an image in the
/// text's colour (it is drawn as a mask), standing on the baseline with its depth below
/// it, and what it says in words (its source), which is what the run's characters are
/// where the figure is not drawn and what is copied or read aloud.
public struct InlineFigure: Hashable, @unchecked Sendable {
    public let image: CGImage
    /// Pixels to a point.
    public let scale: CGFloat
    /// Its size and its depth below the baseline, in points.
    public let width: CGFloat
    public let height: CGFloat
    public let descent: CGFloat
    public let alt: String
    let key: String

    public static func == (a: InlineFigure, b: InlineFigure) -> Bool { a.key == b.key }
    public func hash(into hasher: inout Hasher) { hasher.combine(key) }

    /// The figure as a run of text: its words, carrying it and its clean source text.
    public var run: AttributedString {
        var a = AttributedString(alt)
        a[InlineFigureAttribute.self] = self
        a[SourceTextAttribute.self] = alt
        return a
    }

    /// The figure as a piece of a `Text`, on the baseline, in the text's colour.
    public var text: Text {
        Text(Image(image, scale: scale, label: Text(alt)).renderingMode(.template)).baselineOffset(-descent)
    }
}

/// The attribute that makes a run of text a figure.
public enum InlineFigureAttribute: AttributedStringKey {
    public typealias Value = InlineFigure
    public static let name = "co.fwoar.moldable.figure"
}

/// Source text carried by an `AttributedString` run whose rendered glyphs differ from
/// the underlying document text (`""` for synthetic decorations such as `" ✎"`, or TeX
/// source for an `InlineFigure` `U+FFFC` attachment).
public enum SourceTextAttribute: AttributedStringKey {
    public typealias Value = String
    public static let name = "co.fwoar.moldable.sourceText"
}

/// Clean passage projection from attributed runs: synthetic decoration runs (`""`) are
/// omitted and figure attachments (`U+FFFC`) expand back to their source text.
public enum ProseSource {
    public static let nsKey = NSAttributedString.Key(SourceTextAttribute.name)

    public static func passage(in text: AttributedString) -> String {
        var out = ""
        for run in text.runs {
            if let source = run.attributes[SourceTextAttribute.self] {
                out += source
            } else if let figure = run.attributes[InlineFigureAttribute.self] {
                out += figure.alt
            } else {
                out += String(text[run.range].characters)
            }
        }
        return out.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func passage(in attributed: NSAttributedString, range: NSRange) -> String {
        let full = NSRange(location: 0, length: attributed.length)
        let clamped = NSIntersectionRange(full, range)
        guard clamped.length > 0 else { return "" }
        var out = ""
        let raw = attributed.string as NSString
        attributed.enumerateAttribute(nsKey, in: clamped, options: []) { value, subrange, _ in
            if let source = value as? String {
                out += source
            } else {
                out += raw.substring(with: subrange)
            }
        }
        return out.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Build a plain `NSAttributedString` mirroring how `SelectableProse` substitutes
    /// `U+FFFC` attachments for `InlineFigure` runs while preserving `nsKey` source tags.
    public static func attributedWithAttachments(_ text: AttributedString) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in text.runs {
            if let figure = run.attributes[InlineFigureAttribute.self] {
                let source = run.attributes[SourceTextAttribute.self] ?? figure.alt
                out.append(NSAttributedString(string: "\u{FFFC}", attributes: [nsKey: source]))
                continue
            }
            let piece = String(text[run.range].characters)
            var attrs: [NSAttributedString.Key: Any] = [:]
            if let source = run.attributes[SourceTextAttribute.self] {
                attrs[nsKey] = source
            }
            if let url = run.link {
                attrs[.link] = url
            }
            out.append(NSAttributedString(string: piece, attributes: attrs))
        }
        return out
    }
}

/// A run of text as a `Text`: its figures drawn as figures.
enum FigureText {
    static func hasFigures(_ text: AttributedString) -> Bool {
        text.runs.contains { $0.attributes[InlineFigureAttribute.self] != nil }
    }

    static func text(_ text: AttributedString, piece: (AttributedString.Runs.Run, Text) -> Text = { $1 }) -> Text {
        guard hasFigures(text) else { return Text(text) }
        return text.runs.reduce(Text("")) { out, run in
            if let figure = run.attributes[InlineFigureAttribute.self] { return out + figure.text }
            return out + piece(run, Text(AttributedString(text[run.range])))
        }
    }
}

/// A figure on a line of its own (a displayed formula), centred; sideways where it is
/// wider than its place.
public struct FigureView: View {
    let figure: InlineFigure

    public init(_ figure: InlineFigure) { self.figure = figure }

    public var body: some View {
        SidewaysIfWide {
            Image(figure.image, scale: figure.scale, label: Text(figure.alt))
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Formulas as figures: MathML laid out (`MathLayout`) and drawn at a size, kept once
/// made (a page drawn again draws its formulas from here).
@MainActor
public enum MathFigure {
    private static var made: [String: InlineFigure] = [:]

    /// The size of the body's text: a formula in a paragraph is set at it.
    public static var bodySize: CGFloat { bodySize(for: .large) }

    public static func bodySize(for typeSize: DynamicTypeSize) -> CGFloat {
        #if os(iOS)
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        return UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize
        #else
        return NSFont.systemFontSize
        #endif
    }

    /// MathML (a `<math>`, as KaTeX writes it, displayed or not as it says) -> its
    /// figure, or nil where there is no `<math>` in it (KaTeX's error, drawn as text).
    public static func figure(mathml: String, size: CGFloat? = nil, scale: CGFloat = 3) -> InlineFigure? {
        let size = size ?? bodySize
        let key = "\(size) \(scale) \(mathml)"
        if let kept = made[key] { return kept }
        guard let root = MathParser.parse(mathml) else { return nil }
        let alt = root.find("annotation")?.content ?? ""
        let b = MathLayout.box(root, MathStyle(base: size, display: false, level: 0))
        let pad = (size * 0.1).rounded(.up)
        let width = (b.width + 2 * pad).rounded(.up)
        let height = (b.ascent + b.descent + 2 * pad).rounded(.up)
        guard width > 0, height > 0,
            let ctx = CGContext(
                data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.textMatrix = .identity
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        let descent = pad + b.descent
        b.draw(ctx, pad, descent)
        guard let image = ctx.makeImage() else { return nil }
        let figure = InlineFigure(image: image, scale: scale, width: width, height: height, descent: descent, alt: alt, key: key)
        made[key] = figure
        return figure
    }
}

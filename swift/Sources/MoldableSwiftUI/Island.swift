import MoldableCore
import SwiftUI

/// A pane the port has no concrete view for: the HTML the framework draws for it,
/// shown as styled text, so every document can be shown from the start. (Its
/// scripts, its gadgets and its interaction are the web's and do not come with it;
/// a pane that needs them is given a concrete view.)
public struct Island: View {
    public let html: String
    /// Where its links are followed (none: by the view it is drawn in).
    public let ctx: PaneContext?

    public init(html: String, ctx: PaneContext? = nil) {
        self.html = html
        self.ctx = ctx
    }

    public var body: some View {
        if let ctx {
            text.environment(\.openURL, OpenURLAction { ctx.open($0) })
        } else {
            text
        }
    }

    private var text: some View {
        Text(Island.attributed(html))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        // no accessibility label of its own: the text is read as itself. (On the Mac
        // selectable text is an AppKit text view, and a label put on it was asked of
        // that view again without end — a crash as soon as a client read the pane.)
    }

    @MainActor static var cache: [String: AttributedString] = [:]

    /// The HTML read as attributed text (on the main thread, as the reader requires).
    @MainActor static func attributed(_ html: String) -> AttributedString {
        if let hit = cache[html] { return hit }
        let styled = "<div style=\"font-family: -apple-system; font-size: 13px\">\(Island.presentingLinks(html))</div>"
        var out = AttributedString(Island.plain(html))
        if let data = styled.data(using: .utf8),
            let read = try? NSAttributedString(
                data: data,
                options: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue,
                ],
                documentAttributes: nil)
        {
            out = Island.inheritingColor(AttributedString(read))
        }
        cache[html] = out
        return out
    }

    /// The text without the colours the HTML reader fixed (black text, white behind
    /// it, whatever the appearance): it takes the colours of where it is drawn, so it
    /// reads in dark mode as in light. Links stay links, drawn in the tint.
    static func inheritingColor(_ text: AttributedString) -> AttributedString {
        var text = text
        for run in text.runs {
            #if os(macOS)
            text[run.range].appKit.foregroundColor = nil
            text[run.range].appKit.backgroundColor = nil
            #else
            text[run.range].uiKit.foregroundColor = nil
            text[run.range].uiKit.backgroundColor = nil
            #endif
            text[run.range].foregroundColor = nil
            text[run.range].backgroundColor = nil
        }
        return text
    }

    /// The HTML with each link that presents an object (an `a` with `data-pt`: the
    /// browser reads its presentation from `data-pt`, `data-pobj`, `data-eid` and
    /// `data-pisa`) pointing at that presentation instead, so following it is the select
    /// gesture on the object, as a click on it is in the browser.
    static func presentingLinks(_ html: String) -> String {
        var out = ""
        var rest = Substring(html)
        while let open = rest.range(of: "<a ") {
            out += rest[..<open.lowerBound]
            guard let close = tagEnd(rest[open.lowerBound...]) else { break }
            let tag = rest[open.lowerBound..<close]
            out += presenting(String(tag))
            rest = rest[close...]
        }
        return out + rest
    }

    /// Where a tag that starts `text` ends (after its `>`), quoted values skipped.
    private static func tagEnd(_ text: Substring) -> String.Index? {
        var quote: Character?
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == ">" {
                return text.index(after: i)
            }
            i = text.index(after: i)
        }
        return nil
    }

    /// An `a` tag's attributes, by name (values unescaped).
    static func attributes(_ tag: String) -> [String: String] {
        var out: [String: String] = [:]
        var i = tag.index(tag.startIndex, offsetBy: 2)
        func skipSpace() { while i < tag.endIndex, tag[i].isWhitespace { i = tag.index(after: i) } }
        while i < tag.endIndex {
            skipSpace()
            let nameStart = i
            while i < tag.endIndex, !tag[i].isWhitespace, tag[i] != "=", tag[i] != ">", tag[i] != "/" { i = tag.index(after: i) }
            let name = String(tag[nameStart..<i]).lowercased()
            if name.isEmpty {
                if i < tag.endIndex { i = tag.index(after: i) }
                continue
            }
            skipSpace()
            guard i < tag.endIndex, tag[i] == "=" else {
                out[name] = ""
                continue
            }
            i = tag.index(after: i)
            skipSpace()
            var value = ""
            if i < tag.endIndex, tag[i] == "\"" || tag[i] == "'" {
                let q = tag[i]
                i = tag.index(after: i)
                let start = i
                while i < tag.endIndex, tag[i] != q { i = tag.index(after: i) }
                value = String(tag[start..<i])
                if i < tag.endIndex { i = tag.index(after: i) }
            } else {
                let start = i
                while i < tag.endIndex, !tag[i].isWhitespace, tag[i] != ">" { i = tag.index(after: i) }
                value = String(tag[start..<i])
            }
            out[name] = unescaped(value)
        }
        return out
    }

    private static func unescaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// An `a` tag pointing at the object it presents, if it presents one.
    private static func presenting(_ tag: String) -> String {
        let attrs = attributes(tag)
        guard let type = attrs["data-pt"], !type.isEmpty else { return tag }
        var p: [String: JSON] = ["type": .string(type)]
        if let object = attrs["data-pobj"] { p["object"] = .string(object) }
        if let eid = attrs["data-eid"].flatMap(Double.init) { p["eid"] = .number(eid) }
        if let also = attrs["data-pisa"], !also.isEmpty { p["also"] = .array(also.split(separator: " ").map { .string(String($0)) }) }
        if attrs["data-pvalue"] != nil { p["value"] = .bool(true) }
        guard let url = PresentationLink.url(for: .object(p)) else { return tag }
        var kept = attrs.filter { $0.key != "href" && $0.key != "a" }.map { "\($0.key)=\"\(escaped($0.value))\"" }.sorted()
        kept.insert("href=\"\(escaped(url.absoluteString))\"", at: 0)
        return "<a " + kept.joined(separator: " ") + ">"
    }

    private static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The text of HTML without its tags, where it cannot be read as HTML.
    static func plain(_ html: String) -> String {
        var out = ""
        var inTag = false
        for c in html {
            if c == "<" { inTag = true } else if c == ">" { inTag = false } else if !inTag { out.append(c) }
        }
        return out
    }
}

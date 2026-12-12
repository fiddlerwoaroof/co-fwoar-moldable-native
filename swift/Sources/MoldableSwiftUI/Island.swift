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
    /// The views with a table of their own the pane is drawn inside, innermost first
    /// (the pane's "views"): its presentations are inside them too.
    public let views: [String]

    public init(html: String, ctx: PaneContext? = nil, views: [String] = []) {
        self.html = html
        self.ctx = ctx
        self.views = views
    }

    public var body: some View {
        if let ctx {
            text.environment(\.openURL, OpenURLAction { ctx.open($0) })
        } else {
            text
        }
    }

    private var text: some View {
        Text(Island.attributed(html, views: views))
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
    @MainActor static func attributed(_ html: String, views: [String] = []) -> AttributedString {
        // (the same markup inside other views is another text: its links say them)
        let key = views.isEmpty ? html : views.joined(separator: " ") + "\u{0}" + html
        if let hit = cache[key] { return hit }
        let styled =
            "<div style=\"font-family: -apple-system; font-size: 13px\">\(Island.presentingLinks(html, views: views))</div>"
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
        cache[key] = out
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
    ///
    /// A presentation says the views with a table of their own it is drawn inside
    /// ("views", innermost first), as the browser reads them off the elements around it:
    /// the `data-scope` of the link and of each element it is in, then `outer` — the
    /// views the island's pane is itself inside. So a gesture on it is resolved inside
    /// those views, where their own translators apply.
    static func presentingLinks(_ html: String, views outer: [String] = []) -> String {
        // (markup that names no view and stands in none: only the links are read)
        let scoped = !outer.isEmpty || html.contains("data-scope=")
        var out = ""
        var rest = Substring(html)
        // the elements open where the reading is, each with the views it says
        var open: [(name: String, views: [String])] = []
        while let lt = rest.firstIndex(of: "<") {
            out += rest[..<lt]
            rest = rest[lt...]
            let after = rest.index(after: lt)
            guard after < rest.endIndex else { break }
            if rest[after] == "/" {
                guard let gt = rest.firstIndex(of: ">") else { break }
                let name = rest[rest.index(after: after)..<gt].trimmingCharacters(in: .whitespaces).lowercased()
                if let i = open.lastIndex(where: { $0.name == name }) { open.removeSubrange(i...) }
                out += rest[...gt]
                rest = rest[rest.index(after: gt)...]
            } else if rest[after].isLetter {
                guard let close = tagEnd(rest) else { break }
                let (name, tag) = opening(String(rest[..<close]), in: scoped ? open : nil, outer)
                out += tag.text
                if scoped, !voids.contains(name), !tag.text.hasSuffix("/>") { open.append((name, tag.views)) }
                rest = rest[close...]
            } else {
                out.append("<")
                rest = rest[after...]
            }
        }
        return out + rest
    }

    /// An opening tag read: its element's name, the tag as it is kept — a link that
    /// presents an object pointing at its presentation, which says the views it is in
    /// (its own, those of the elements `open` around it, then `outer`) — and the views
    /// the element itself says (`data-scope`). `open` nil: no view is looked for.
    private static func opening(
        _ tag: String, in open: [(name: String, views: [String])]?, _ outer: [String]
    ) -> (name: String, tag: (text: String, views: [String])) {
        let name = String(tag.dropFirst().prefix { $0.isLetter || $0.isNumber || $0 == "-" }).lowercased()
        var own: [String] = []
        if open != nil, tag.contains("data-scope="), let said = attributes("<a" + tag.dropFirst(1 + name.count))["data-scope"] {
            own = said.split(separator: " ").map(String.init)
        }
        guard name == "a" else { return (name, (tag, own)) }
        var views: [String] = []
        for v in own + (open ?? []).reversed().flatMap(\.views) + outer where !views.contains(v) { views.append(v) }
        return (name, (presenting(tag, views: views), own))
    }

    /// The elements that hold nothing, and so are never closed.
    private static let voids: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr",
    ]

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
    private static func presenting(_ tag: String, views: [String] = []) -> String {
        let attrs = attributes(tag)
        guard let type = attrs["data-pt"], !type.isEmpty else { return tag }
        var p: [String: JSON] = ["type": .string(type)]
        if let object = attrs["data-pobj"] { p["object"] = .string(object) }
        if let eid = attrs["data-eid"].flatMap(Double.init) { p["eid"] = .number(eid) }
        if let also = attrs["data-pisa"], !also.isEmpty { p["also"] = .array(also.split(separator: " ").map { .string(String($0)) }) }
        if attrs["data-pvalue"] != nil { p["value"] = .bool(true) }
        if !views.isEmpty { p["views"] = .array(views.map(JSON.string)) }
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

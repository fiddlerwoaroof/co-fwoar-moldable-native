import MoldableCore
import SwiftUI

/// A pane the port has no concrete view for: the HTML the framework draws for it,
/// shown as styled text, so every document can be shown from the start. (Its
/// scripts, its gadgets and its interaction are the web's and do not come with it;
/// a pane that needs them is given a concrete view.)
public struct Island: View {
    public let html: String

    public init(html: String) { self.html = html }

    public var body: some View {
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
        let styled = "<div style=\"font-family: -apple-system; font-size: 13px\">\(html)</div>"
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
            out = AttributedString(read)
        }
        cache[html] = out
        return out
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

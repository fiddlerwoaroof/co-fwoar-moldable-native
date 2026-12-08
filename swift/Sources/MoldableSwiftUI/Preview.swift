import MoldableCore
import SwiftUI

/// A run of text whose presentations preview where the pointer rests on them: what the
/// application shows of one before it is followed (`FrameManager.preview`), in a
/// popover beside it. A convenience of a pointer only: a tap still follows the link,
/// and where there is no pointer (or the platform cannot say where a link is drawn)
/// the text is drawn as it always was.
struct PreviewingText: View {
    let text: AttributedString
    let pane: PaneContext

    var body: some View {
        if pane.manager.preview != nil, #available(macOS 15, iOS 18, *) {
            HoverPreviewText(text: text, pane: pane)
        } else {
            FigureText.text(text)
        }
    }
}

/// A presentation's link drawn in a run, marked so its place can be found once drawn.
@available(macOS 15, iOS 18, *)
struct LinkMark: TextAttribute {
    let url: URL
}

/// Where a link was drawn, in the text's own space.
struct LinkSpot: Identifiable, Equatable {
    let url: URL
    let rect: CGRect
    var id: String { "\(url.absoluteString) \(rect.minX) \(rect.minY)" }
}

private struct LinkSpotsKey: PreferenceKey {
    static let defaultValue: [LinkSpot] = []
    static func reduce(value: inout [LinkSpot], nextValue: () -> [LinkSpot]) { value += nextValue() }
}

@available(macOS 15, iOS 18, *)
struct HoverPreviewText: View {
    let text: AttributedString
    let pane: PaneContext
    @State private var spots: [LinkSpot] = []
    @State private var resting: LinkSpot?
    @State private var shown: LinkSpot?
    @State private var inCard = false
    @State private var onLink = false
    @State private var pending: Task<Void, Never>?

    /// Hover intent before a card shows, and the grace to travel from link to card (the
    /// browser's).
    static let showAfter = Duration.milliseconds(380)
    static let hideAfter = Duration.milliseconds(220)

    /// The text, each link carrying its mark (a presentation's for its card; any link
    /// for the pointer over it).
    static func marked(_ text: AttributedString) -> Text {
        text.runs.reduce(Text("")) { out, run in
            if let figure = run.attributes[InlineFigureAttribute.self] { return out + figure.text }
            let piece = Text(AttributedString(text[run.range]))
            guard let url = run.link else { return out + piece }
            return out + piece.customAttribute(LinkMark(url: url))
        }
    }

    var body: some View {
        HoverPreviewText.marked(text)
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { geo in
                    Color.clear.preference(key: LinkSpotsKey.self, value: Self.spots(layouts, geo))
                }
                .allowsHitTesting(false)
            }
            .onPreferenceChange(LinkSpotsKey.self) { spots = $0 }
            .onContinuousHover { phase in
                switch phase {
                case .active(let at):
                    let spot = spots.first { $0.rect.insetBy(dx: -2, dy: -2).contains(at) }
                    point(at: spot != nil)
                    rest(on: spot.flatMap { PresentationLink.presentation(in: $0.url) == nil ? nil : $0 })
                case .ended:
                    point(at: false)
                    rest(on: nil)
                }
            }
            .popover(item: $shown, attachmentAnchor: .rect(.rect(shown?.rect ?? .zero)), arrowEdge: .bottom) { spot in
                card(spot)
                    .onHover { inCard = $0 }
                    .presentationCompactAdaptation(.popover)
            }
    }

    /// The pointer over a link is a hand, as a link's is everywhere; off it, what text
    /// that can be selected has. (Said at each move: the text's own cursor is an
    /// I-beam over all of it, links included.)
    func point(at link: Bool) {
        #if os(macOS)
        if link {
            NSCursor.pointingHand.set()
            onLink = true
        } else if onLink {
            NSCursor.iBeam.set()
            onLink = false
        }
        #endif
    }

    @ViewBuilder func card(_ spot: LinkSpot) -> some View {
        if let p = PresentationLink.presentation(in: spot.url), let drawn = pane.manager.preview?(p, pane) {
            drawn
        }
    }

    /// The pointer on a link (or off every one): its card after a moment's rest; off,
    /// the card goes after a moment's grace unless the pointer is on it.
    func rest(on spot: LinkSpot?) {
        guard spot?.url != resting?.url else { return }
        resting = spot
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: spot == nil ? Self.hideAfter : Self.showAfter)
            guard !Task.isCancelled else { return }
            if let spot {
                if let p = PresentationLink.presentation(in: spot.url), pane.manager.preview?(p, pane) != nil { shown = spot }
            } else if !inCard {
                shown = nil
            }
        }
    }

    /// Where each marked link was drawn.
    static func spots(_ layouts: [Text.LayoutKey.AnchoredLayout], _ geo: GeometryProxy) -> [LinkSpot] {
        var out: [LinkSpot] = []
        for anchored in layouts {
            let origin = geo[anchored.origin]
            for line in anchored.layout {
                for run in line {
                    guard let mark = run[LinkMark.self] else { continue }
                    out.append(LinkSpot(url: mark.url, rect: run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)))
                }
            }
        }
        return out
    }
}

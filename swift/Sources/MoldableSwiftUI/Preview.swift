import MoldableCore
import SwiftUI

/// A run of text whose links are the presentations they are: on the Mac each has its menu
/// under a right click, is dragged and dropped on (`LinkHandle`), and previews where the
/// pointer rests on it — what the application shows of one before it is followed
/// (`FrameManager.preview`), in a popover beside it. Of a pointer only: a tap still follows
/// the link, and where the platform cannot say where a link is drawn the text is drawn as
/// it always was.
struct PreviewingText: View {
    let text: AttributedString
    let pane: PaneContext

    var body: some View {
        if #available(macOS 15, iOS 18, *), text.runs.contains(where: { $0.link != nil }) {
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
            #if os(macOS)
        .overlay(alignment: .topLeading) {
            ForEach(spots) { spot in
                if let presentation = PresentationLink.presentation(in: spot.url) {
                    LinkHandle(presentation: presentation, url: spot.url, pane: pane)
                    .frame(width: spot.rect.width, height: spot.rect.height)
                    .offset(x: spot.rect.minX, y: spot.rect.minY)
                }
            }
        }
            #endif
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

#if os(macOS)
/// What takes the pointer's events over a presentation's link in a run of text, which has no
/// gestures of its own but a click: the same as any presentation's (`PresentationView`).
/// The text around it is selected by dragging as ever, over the link too; a drag that
/// begins on the link drags what it presents.
@available(macOS 15, *)
struct LinkHandle: View {
    let presentation: JSON
    let url: URL
    let pane: PaneContext

    var body: some View {
        let session = pane.session
        let menu = session.answer(for: presentation).menu
        let handle = Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                // What a click does is the table's in force where the link is (an
                // inspector's column drills into it); only a link that no translator
                // answers is followed as an address.
                let gesture = PresentationView.clickGesture
                if session.answer(for: presentation).hit(gesture) != nil {
                    let given = pane.given
                    Task { await session.gesture(gesture, on: presentation, given: given) }
                } else if gesture == "select" {
                    _ = pane.open(url)
                }
            }
            .draggable(dragged()) {
                Text(presentation.presentationTitle).padding(4)
            }
            .modifier(DropTarget(presentation: presentation, ctx: pane))
            // (the text says the link to VoiceOver, and follows it)
            .accessibilityHidden(true)
        if menu.isEmpty {
            handle
        } else {
            handle.contextMenu { MenuItems(items: menu, presentation: presentation, session: session, given: pane.given) }
        }
    }

    private func dragged() -> PresentationItem {
        pane.session.dragBegan(presentation)
        return PresentationItem(presentation)
    }
}
#endif

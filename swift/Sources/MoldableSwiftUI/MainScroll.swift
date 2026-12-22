import MoldableCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

// The main part of the window's scroll, moved where a command asks (the `:scroll` effect:
// Home, End, Page Up and Page Down are the frame's commands, heard by the one loop). The
// port decides nothing of which key does what: it moves the platform's scroll view —
// the one a SwiftUI `ScrollView` is drawn in — the way the platform pages it.

/// A page of a scroll `visible` high, as the platform pages one: all of it but a strip
/// kept in sight (`overlap`), and never less than half.
func pageLength(visible: CGFloat, overlap: CGFloat) -> CGFloat {
    max(visible - overlap, visible / 2)
}

/// Where a scroll goes for `where` ("top", "bottom", "page-up", "page-down"), its
/// offset from the top being `at`, of `extent` it can move through (0...extent), a page
/// being `page` long -> the new offset, or nil for what is not a place to go.
func scrolled(_ place: String, at: CGFloat, extent: CGFloat, page: CGFloat) -> CGFloat? {
    let end = max(0, extent)
    let to: CGFloat
    switch place {
    case "top": to = 0
    case "bottom": to = end
    case "page-up": to = at - page
    case "page-down": to = at + page
    default: return nil
    }
    return min(max(0, to), end)
}

extension View {
    /// Inside a `ScrollView`'s content: the scroll it is in is the window's main one, moved
    /// where the session's `:scroll` effect asks.
    func mainScroll(_ session: Session) -> some View { modifier(MainScrollModifier(session: session)) }
}

private struct MainScrollModifier: ViewModifier {
    let session: Session

    func body(content: Content) -> some View {
        content.background(
            MainScrollHandle(count: session.scrollings, place: session.scrollAsked).frame(width: 0, height: 0))
    }
}

#if os(macOS)
private struct MainScrollHandle: NSViewRepresentable {
    let count: Int
    let place: String?

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ view: NSView, context: Context) {
        guard count != context.coordinator.seen else { return }
        let first = context.coordinator.seen == nil
        context.coordinator.seen = count
        guard !first, let place else { return }
        // (after this update: the scroll view is the one the view is in now)
        DispatchQueue.main.async { MainScrollHandle.move(view.enclosingScrollView, to: place) }
    }

    func makeCoordinator() -> Seen { Seen() }

    final class Seen {
        var seen: Int?
    }

    @MainActor static func move(_ scroll: NSScrollView?, to place: String) {
        guard let scroll, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let visible = clip.bounds.height
        let extent = document.frame.height - visible
        let flipped = document.isFlipped
        let fromTop = flipped ? clip.bounds.origin.y : extent - clip.bounds.origin.y
        let page = pageLength(visible: visible, overlap: max(scroll.verticalPageScroll, 24))
        guard let to = scrolled(place, at: fromTop, extent: extent, page: page) else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: flipped ? to : extent - to))
        scroll.reflectScrolledClipView(clip)
        if place == "bottom" {
            // (a page drawn a row at a time grows as its last rows are drawn: to its end again)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                let extent = document.frame.height - clip.bounds.height
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: document.isFlipped ? max(0, extent) : 0))
                scroll.reflectScrolledClipView(clip)
            }
        }
    }
}
#else
private struct MainScrollHandle: UIViewRepresentable {
    let count: Int
    let place: String?

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard count != context.coordinator.seen else { return }
        let first = context.coordinator.seen == nil
        context.coordinator.seen = count
        guard !first, let place else { return }
        DispatchQueue.main.async { MainScrollHandle.move(MainScrollHandle.scroll(around: view), to: place) }
    }

    func makeCoordinator() -> Seen { Seen() }

    final class Seen {
        var seen: Int?
    }

    @MainActor static func scroll(around view: UIView) -> UIScrollView? {
        var at = view.superview
        while let v = at {
            if let scroll = v as? UIScrollView { return scroll }
            at = v.superview
        }
        return nil
    }

    @MainActor static func move(_ scroll: UIScrollView?, to place: String) {
        guard let scroll else { return }
        let inset = scroll.adjustedContentInset
        let visible = scroll.bounds.height - inset.top - inset.bottom
        let extent = scroll.contentSize.height - visible
        let fromTop = scroll.contentOffset.y + inset.top
        let page = pageLength(visible: visible, overlap: 44)
        guard let to = scrolled(place, at: fromTop, extent: extent, page: page) else { return }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: to - inset.top), animated: true)
    }
}
#endif

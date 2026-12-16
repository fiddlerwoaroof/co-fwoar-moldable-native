import MoldableCore
import SwiftUI

extension EnvironmentValues {
    /// Whether prose drawn here is what is shown (the page's own column, not the rail
    /// beside it or a preview): where a passage selected can be acted on.
    @Entry public var proseIsShown = false
    /// Whether prose drawn here is set back (a quotation): drawn in the secondary colour.
    @Entry var proseIsSetBack = false
}

/// Classification of a link inside prose: a Moldable presentation link (carrying its
/// applicable command-table menu), an internal route link, or an external URL (handled by
/// the platform's default menu).
enum ProseLinkKind {
    case presentation(JSON)
    case internalRoute(canCopy: Bool)
    case external

    static func classify(_ url: URL) -> ProseLinkKind {
        if let p = PresentationLink.presentation(in: url) {
            return .presentation(p)
        }
        if url.scheme == nil || url.scheme == "app" {
            return .internalRoute(canCopy: true)
        }
        if url.scheme == "moldable-note" {
            return .internalRoute(canCopy: false)
        }
        return .external
    }
}

/// Semantic text style extracted from an environment or attribute `SwiftUI.Font` so prose
/// respects `.font(...)` modifiers without dropping down to hardcoded `.body` on iOS.
enum ProseTextStyle: Equatable, Sendable {
    case largeTitle
    case title
    case title2
    case title3
    case headline
    case subheadline
    case body
    case callout
    case footnote
    case caption
    case caption2
}

struct ProseFontSpec: Equatable, Sendable {
    let style: ProseTextStyle
    let monospaced: Bool

    init(style: ProseTextStyle = .body, monospaced: Bool = false) {
        self.style = style
        self.monospaced = monospaced
    }

    init(for font: Font?) {
        guard let font else {
            self = ProseFontSpec()
            return
        }
        let table: [(Font, ProseTextStyle)] = [
            (.largeTitle, .largeTitle),
            (.title, .title),
            (.title2, .title2),
            (.title3, .title3),
            (.headline, .headline),
            (.subheadline, .subheadline),
            (.body, .body),
            (.callout, .callout),
            (.footnote, .footnote),
            (.caption, .caption),
            (.caption2, .caption2),
        ]
        for (base, style) in table {
            if font == base {
                self = ProseFontSpec(style: style, monospaced: false)
                return
            }
            if font == base.monospaced() {
                self = ProseFontSpec(style: style, monospaced: true)
                return
            }
        }
        self = ProseFontSpec()
    }
}

/// Pure predicate deciding whether the hover-exit delay should close an open preview card.
enum ProseHoverPolicy {
    static func shouldDismiss(restingURL: URL?, inCard: Bool) -> Bool {
        restingURL == nil && !inCard
    }
}

#if os(iOS)
import UIKit

/// Unified iOS/iPadOS prose view: read-only `UITextView` that projects clean source
/// passages via `SourceTextAttribute` (never polluted by `" ✎"` markers or `U+FFFC`
/// math attachments), preserves Moldable presentation menus and system external-link
/// menus on long-press, and shows iPad `UIPointerInteraction` link hover previews.
struct SelectableProse: UIViewRepresentable {
    let text: AttributedString
    let ctx: PaneContext
    var allowsSelectionActions = true
    @Environment(\.openURL) private var openURL
    @Environment(\.font) private var envFont
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.proseIsSetBack) private var setBack

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        view.addInteraction(UIPointerInteraction(delegate: context.coordinator))
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.prose = self
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let next = SelectableProse.uiText(text, traits: traits, setBack: setBack, defaultFont: envFont)
        if !view.attributedText.isEqual(to: next) {
            view.attributedText = next
        }
        view.linkTextAttributes = [.foregroundColor: UIColor(Color.accentColor)]
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        if let width = proposal.width, width.isFinite {
            let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            return CGSize(width: width, height: ceil(size.height))
        }
        let natural = uiView.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        return CGSize(width: ceil(natural.width), height: ceil(natural.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator(prose: self) }

    /// Convert `text` into UIKit attributes while preserving `ProseSource.nsKey` on
    /// synthetic runs and `InlineFigure` attachments, using `defaultFont` when a run
    /// sets no font of its own.
    static func uiText(
        _ text: AttributedString,
        traits: UITraitCollection,
        setBack: Bool,
        defaultFont: Font? = nil
    ) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let baseFont = uiFont(for: defaultFont, traits: traits)
        for run in text.runs {
            if let figure = run.attributes[InlineFigureAttribute.self] {
                let source = run.attributes[SourceTextAttribute.self] ?? figure.alt
                out.append(attachment(figure, source: source, color: setBack ? .secondaryLabel : .label))
                continue
            }
            let piece = String(text[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            let font = font(run, intent: intent, base: baseFont, traits: traits)
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: setBack ? UIColor.secondaryLabel : UIColor.label,
            ]
            if let source = run.attributes[SourceTextAttribute.self] {
                attrs[ProseSource.nsKey] = source
            }
            if let color = run.attributes[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] {
                attrs[.foregroundColor] = UIColor(color)
            }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if run.attributes[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] != nil {
                attrs[.underlineStyle] = NSUnderlineStyle.single.union(.patternDot).rawValue
            }
            if let offset = run.attributes[AttributeScopes.SwiftUIAttributes.BaselineOffsetAttribute.self] {
                attrs[.baselineOffset] = offset
            }
            if let url = run.link { attrs[.link] = url }
            out.append(NSAttributedString(string: piece, attributes: attrs))
        }
        return out
    }

    private static func textStyle(for style: ProseTextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        }
    }

    static func uiFont(for swiftFont: Font?, traits: UITraitCollection) -> UIFont {
        let spec = ProseFontSpec(for: swiftFont)
        let preferred = UIFont.preferredFont(forTextStyle: textStyle(for: spec.style), compatibleWith: traits)
        if spec.monospaced {
            return UIFont.monospacedSystemFont(ofSize: preferred.pointSize, weight: .regular)
        }
        return preferred
    }

    static func font(
        _ run: AttributedString.Runs.Run,
        intent: InlinePresentationIntent,
        base: UIFont,
        traits: UITraitCollection
    ) -> UIFont {
        let fontAttr = run.attributes[AttributeScopes.SwiftUIAttributes.FontAttribute.self]
        var font = fontAttr != nil ? uiFont(for: fontAttr, traits: traits) : base
        if intent.contains(.code) {
            font = UIFont.monospacedSystemFont(ofSize: font.pointSize * 0.94, weight: .regular)
        }
        var symbolic: UIFontDescriptor.SymbolicTraits = []
        if intent.contains(.stronglyEmphasized) { symbolic.insert(.traitBold) }
        if intent.contains(.emphasized) { symbolic.insert(.traitItalic) }
        if !symbolic.isEmpty, let d = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(symbolic)) {
            font = UIFont(descriptor: d, size: font.pointSize)
        }
        return font
    }

    static func attachment(_ figure: InlineFigure, source: String, color: UIColor) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = UIImage(cgImage: figure.image, scale: figure.scale, orientation: .up).withRenderingMode(.alwaysTemplate)
        attachment.bounds = CGRect(x: 0, y: -figure.descent, width: figure.width, height: figure.height)
        let out = NSMutableAttributedString(attachment: attachment)
        out.addAttributes(
            [.foregroundColor: color, ProseSource.nsKey: source],
            range: NSRange(location: 0, length: out.length)
        )
        return out
    }
}

extension SelectableProse {
    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIPointerInteractionDelegate, UIPopoverPresentationControllerDelegate {
        var prose: SelectableProse
        private var restingURL: URL?
        private var shownURL: URL?
        private var inCard = false
        private var hoverTask: Task<Void, Never>?
        private weak var previewPopover: UIViewController?
        private weak var hoverHostView: UITextView?

        init(prose: SelectableProse) { self.prose = prose }

        func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let actions = prose.ctx.manager.selectionActions(in: prose.ctx).filter { $0.isEnabled(prose.ctx) }
            guard prose.allowsSelectionActions, !actions.isEmpty, range.length > 0 else { return nil }
            let passage = ProseSource.passage(in: view.attributedText, range: range)
            guard !passage.isEmpty else { return nil }
            let ctx = prose.ctx
            let ours = actions.map { action in
                UIAction(title: action.title, image: UIImage(systemName: action.systemImage)) { [weak view] _ in
                    view?.selectedTextRange = nil
                    action.run(passage, ctx)
                }
            }
            var all = suggestedActions
            all.insert(contentsOf: ours, at: min(1, all.count))
            return UIMenu(children: all)
        }

        func textView(_ view: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content else { return defaultAction }
            dismissPreview()
            let open = prose.openURL
            return UIAction { _ in open(url) }
        }

        func textView(
            _ view: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu
        ) -> UITextItem.MenuConfiguration? {
            guard case .link(let url) = textItem.content else { return UITextItem.MenuConfiguration(menu: defaultMenu) }
            dismissPreview()
            let open = prose.openURL
            switch ProseLinkKind.classify(url) {
            case .external:
                return UITextItem.MenuConfiguration(menu: defaultMenu)
            case .internalRoute(let canCopy):
                var items: [UIMenuElement] = [
                    UIAction(title: "Open", image: UIImage(systemName: "arrow.forward")) { _ in open(url) }
                ]
                if canCopy {
                    items.append(
                        UIAction(title: "Copy Link", image: UIImage(systemName: "doc.on.doc")) { _ in
                            UIPasteboard.general.string = url.absoluteString
                        }
                    )
                }
                return UITextItem.MenuConfiguration(menu: UIMenu(children: items))
            case .presentation(let presentation):
                let ctx = prose.ctx
                let session = ctx.session
                var elements: [UIMenuElement] = []
                let answer = session.answer(for: presentation)
                if answer.select != nil {
                    elements.append(UIAction(title: "Open") { _ in open(url) })
                }
                let menuActions = answer.menu.map { item in
                    UIAction(title: item["label"]?.string ?? "?") { _ in
                        Task { await session.choose(item, on: presentation, given: ctx.given) }
                    }
                }
                if !menuActions.isEmpty {
                    elements.append(UIMenu(options: .displayInline, children: menuActions))
                }
                if elements.isEmpty {
                    elements.append(UIAction(title: "Open") { _ in open(url) })
                }
                return UITextItem.MenuConfiguration(menu: UIMenu(children: elements))
            }
        }

        func pointerInteraction(
            _ interaction: UIPointerInteraction,
            regionFor request: UIPointerRegionRequest,
            defaultRegion: UIPointerRegion
        ) -> UIPointerRegion? {
            guard let view = interaction.view as? UITextView else { return defaultRegion }
            if let hit = presentationLinkHit(at: request.location, in: view) {
                scheduleHover(hit: hit, in: view)
                return UIPointerRegion(rect: hit.rect)
            }
            scheduleHover(hit: nil, in: view)
            return defaultRegion
        }

        func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
            nil
        }

        func pointerInteraction(
            _ interaction: UIPointerInteraction, willExit region: UIPointerRegion, animator: any UIPointerInteractionAnimating
        ) {
            if let view = interaction.view as? UITextView {
                scheduleHover(hit: nil, in: view)
            }
        }

        func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle {
            .none
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            inCard = false
            previewPopover = nil
            shownURL = nil
            restingURL = nil
            hoverTask?.cancel()
            hoverTask = nil
        }

        @objc private func onCardHover(_ recognizer: UIHoverGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed:
                inCard = true
                restingURL = nil
                hoverTask?.cancel()
                hoverTask = nil
            case .ended, .cancelled:
                inCard = false
                if let view = hoverHostView {
                    scheduleDismissIfNeeded(in: view)
                }
            default:
                break
            }
        }

        private func presentationLinkHit(at point: CGPoint, in view: UITextView) -> (url: URL, presentation: JSON, rect: CGRect)? {
            guard prose.ctx.manager.preview != nil,
                let attributed = view.attributedText, attributed.length > 0,
                let pos = view.closestPosition(to: point)
            else { return nil }
            let rawOffset = view.offset(from: view.beginningOfDocument, to: pos)
            for candidate in [rawOffset, rawOffset - 1] where candidate >= 0 && candidate < attributed.length {
                var effRange = NSRange(location: 0, length: 0)
                guard let url = attributed.attribute(.link, at: candidate, effectiveRange: &effRange) as? URL,
                    let presentation = PresentationLink.presentation(in: url),
                    let start = view.position(from: view.beginningOfDocument, offset: effRange.location),
                    let end = view.position(from: start, offset: effRange.length),
                    let textRange = view.textRange(from: start, to: end)
                else { continue }
                for sel in view.selectionRects(for: textRange) where sel.rect.insetBy(dx: -4, dy: -4).contains(point) {
                    return (url, presentation, sel.rect)
                }
            }
            return nil
        }

        private func scheduleDismissIfNeeded(in view: UITextView) {
            hoverTask?.cancel()
            hoverTask = Task { @MainActor [weak self, weak view] in
                try? await Task.sleep(for: .milliseconds(220))
                guard let self, !Task.isCancelled, view != nil else { return }
                if ProseHoverPolicy.shouldDismiss(restingURL: self.restingURL, inCard: self.inCard) {
                    self.dismissPreview()
                }
            }
        }

        private func scheduleHover(hit: (url: URL, presentation: JSON, rect: CGRect)?, in view: UITextView) {
            guard hit?.url != restingURL else { return }
            restingURL = hit?.url
            hoverTask?.cancel()
            hoverTask = Task { @MainActor [weak self, weak view] in
                try? await Task.sleep(for: .milliseconds(hit == nil ? 220 : 380))
                guard let self, !Task.isCancelled else { return }
                if let hit, let view {
                    self.presentPreview(for: hit.presentation, url: hit.url, rect: hit.rect, in: view)
                } else if ProseHoverPolicy.shouldDismiss(restingURL: self.restingURL, inCard: self.inCard) {
                    self.dismissPreview()
                }
            }
        }

        private func presentPreview(for presentation: JSON, url: URL, rect: CGRect, in view: UITextView) {
            guard shownURL != url,
                let previewView = prose.ctx.manager.preview?(presentation, prose.ctx),
                let presenter = view.nearestViewController()
            else { return }
            dismissPreview()
            let host = UIHostingController(rootView: previewView)
            host.modalPresentationStyle = .popover
            host.preferredContentSize = host.sizeThatFits(in: CGSize(width: 360, height: 320))
            host.view.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(onCardHover(_:))))
            if let pop = host.popoverPresentationController {
                pop.sourceView = view
                pop.sourceRect = rect
                pop.passthroughViews = [view]
                pop.delegate = self
            }
            presenter.present(host, animated: true)
            previewPopover = host
            hoverHostView = view
            shownURL = url
        }

        private func dismissPreview() {
            hoverTask?.cancel()
            hoverTask = nil
            restingURL = nil
            shownURL = nil
            inCard = false
            if let pop = previewPopover {
                previewPopover = nil
                pop.dismiss(animated: true)
            }
        }
    }
}

private extension UIView {
    func nearestViewController() -> UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let vc = current as? UIViewController { return vc }
            responder = current.next
        }
        return nil
    }
}
#endif

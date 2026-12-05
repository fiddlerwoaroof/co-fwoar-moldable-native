import MoldableCore
import SwiftUI

extension EnvironmentValues {
    /// Whether prose drawn here is what is shown (the page's own column, not the rail
    /// beside it or a preview): where a passage selected can be acted on.
    @Entry public var proseIsShown = false
    /// Whether prose drawn here is set back (a quotation): drawn in the secondary colour.
    @Entry var proseIsSetBack = false
}

#if os(iOS)
import UIKit

/// A paragraph that can be selected and acted on: drawn by UIKit's text view, read only,
/// because a SwiftUI `Text`'s selection is not the application's to read, and its menu
/// cannot be added to. The selection's menu has the application's `selectionActions`
/// beside Copy; a link is followed as a `Text`'s is, through the environment's `openURL`.
struct SelectableProse: UIViewRepresentable {
    let text: AttributedString
    let ctx: PaneContext
    @Environment(\.openURL) private var openURL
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
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.prose = self
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        view.attributedText = SelectableProse.uiText(text, traits: traits, setBack: setBack)
        view.linkTextAttributes = [.foregroundColor: UIColor(Color.accentColor)]
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? UIView.layoutFittingExpandedSize.width
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator(prose: self) }

    /// The paragraph's runs in UIKit's attributes: the body text style at the size asked
    /// for, its emphasis, code, links and colours as a `Text` draws them.
    static func uiText(_ text: AttributedString, traits: UITraitCollection, setBack: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        for run in text.runs {
            if let figure = run.attributes[InlineFigureAttribute.self] {
                out.append(attachment(figure, color: setBack ? .secondaryLabel : .label))
                continue
            }
            let piece = String(text[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            let font = font(run, intent: intent, body: body, traits: traits)
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: setBack ? UIColor.secondaryLabel : UIColor.label,
            ]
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

    /// A run's face: the body's (a note's number smaller), its code, emphasis and weight.
    static func font(_ run: AttributedString.Runs.Run, intent: InlinePresentationIntent, body: UIFont, traits: UITraitCollection) -> UIFont
    {
        var font =
            run.attributes[AttributeScopes.SwiftUIAttributes.FontAttribute.self] == .caption2
            ? UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits) : body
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

    /// A figure in the text: its image as a mask in the text's colour, on the baseline.
    static func attachment(_ figure: InlineFigure, color: UIColor) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = UIImage(cgImage: figure.image, scale: figure.scale, orientation: .up).withRenderingMode(.alwaysTemplate)
        attachment.bounds = CGRect(x: 0, y: -figure.descent, width: figure.width, height: figure.height)
        let out = NSMutableAttributedString(attachment: attachment)
        out.addAttributes([.foregroundColor: color], range: NSRange(location: 0, length: out.length))
        return out
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var prose: SelectableProse
        init(prose: SelectableProse) { self.prose = prose }

        /// The selection's menu: the application's actions on the passage, after Copy.
        func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let actions = prose.ctx.manager.selectionActions
            guard !actions.isEmpty, range.length > 0 else { return nil }
            let passage = (view.text as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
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

        /// A link tapped is followed as a `Text`'s is.
        func textView(_ view: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content else { return defaultAction }
            let open = prose.openURL
            return UIAction { _ in open(url) }
        }

        /// A link held: opened, not offered to Safari (its address is the wiki's own).
        func textView(
            _ view: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu
        ) -> UITextItem.MenuConfiguration? {
            guard case .link(let url) = textItem.content else { return UITextItem.MenuConfiguration(menu: defaultMenu) }
            let open = prose.openURL
            return UITextItem.MenuConfiguration(menu: UIMenu(children: [UIAction(title: "Open") { _ in open(url) }]))
        }
    }
}
#endif

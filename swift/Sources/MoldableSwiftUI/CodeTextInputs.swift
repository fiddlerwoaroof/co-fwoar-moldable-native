import SwiftUI

#if os(iOS)
import UIKit

/// A monospaced multi-line editor configured for queries, refs, schema specs, and
/// Markdown source: no smart quotes, smart dashes, autocapitalization, or autocorrection.
public struct CodeTextEditor: View {
    @Binding var text: String
    let minHeight: CGFloat
    let placeholder: String?
    let accessibilityLabel: String

    public init(
        text: Binding<String>,
        minHeight: CGFloat = 60,
        placeholder: String? = nil,
        accessibilityLabel: String = ""
    ) {
        _text = text
        self.minHeight = minHeight
        self.placeholder = placeholder
        self.accessibilityLabel = accessibilityLabel
    }

    public var body: some View {
        CodeUITextView(text: $text, minHeight: minHeight, accessibilityLabel: accessibilityLabel)
            .overlay(alignment: .topLeading) {
                if text.isEmpty, let placeholder {
                    Text(placeholder)
                        .font(.callout.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// A monospaced single-line text field configured for identifiers, refs, and command
/// arguments: no smart quotes, smart dashes, autocapitalization, or autocorrection.
public struct CodeTextField: View {
    let placeholder: String
    @Binding var text: String
    let accessibilityLabel: String
    let onSubmit: (() -> Void)?

    public init(
        _ placeholder: String,
        text: Binding<String>,
        accessibilityLabel: String? = nil,
        onSubmit: (() -> Void)? = nil
    ) {
        self.placeholder = placeholder
        _text = text
        self.accessibilityLabel = accessibilityLabel ?? placeholder
        self.onSubmit = onSubmit
    }

    public var body: some View {
        CodeUITextField(
            placeholder: placeholder,
            text: $text,
            accessibilityLabel: accessibilityLabel,
            onSubmit: onSubmit
        )
    }
}

private struct CodeUITextView: UIViewRepresentable {
    @Binding var text: String
    let minHeight: CGFloat
    let accessibilityLabel: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.isScrollEnabled = true
        view.font = .monospacedSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 6, left: 2, bottom: 6, right: 2)
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.accessibilityLabel = accessibilityLabel
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.text = $text
        view.accessibilityLabel = accessibilityLabel
        if view.text != text {
            let selected = view.selectedTextRange
            view.text = text
            if let selected, view.isFirstResponder { view.selectedTextRange = selected }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.intrinsicContentSize.width
        let height = max(minHeight, proposal.height ?? minHeight)
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textViewDidChange(_ textView: UITextView) { text.wrappedValue = textView.text ?? "" }
    }
}

private struct CodeUITextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let accessibilityLabel: String
    let onSubmit: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, onSubmit: onSubmit) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.borderStyle = .roundedRect
        field.attributedPlaceholder = Self.prompt(placeholder)
        field.font = .monospacedSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        field.adjustsFontForContentSizeCategory = true
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = onSubmit == nil ? .default : .done
        field.accessibilityLabel = accessibilityLabel
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.text = text
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onSubmit = onSubmit
        if field.attributedPlaceholder?.string != placeholder { field.attributedPlaceholder = Self.prompt(placeholder) }
        field.accessibilityLabel = accessibilityLabel
        if field.text != text { field.text = text }
    }

    /// The placeholder as prose, in the system's face (what is typed is code; what the
    /// field asks for is a sentence, and the monospaced face cut it short on a phone).
    static func prompt(_ placeholder: String) -> NSAttributedString {
        NSAttributedString(
            string: placeholder,
            attributes: [
                .font: UIFont.preferredFont(forTextStyle: .callout),
                .foregroundColor: UIColor.placeholderText,
            ])
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        let measured = uiView.sizeThatFits(
            CGSize(width: proposal.width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        return CGSize(width: proposal.width ?? measured.width, height: max(measured.height, 34))
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        var onSubmit: (() -> Void)?

        init(text: Binding<String>, onSubmit: (() -> Void)?) {
            self.text = text
            self.onSubmit = onSubmit
        }

        @objc func changed(_ field: UITextField) { text.wrappedValue = field.text ?? "" }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            onSubmit?()
            return true
        }
    }
}
#else
/// A monospaced multi-line editor configured for queries, refs, schema specs, and
/// Markdown source: autocorrection disabled.
public struct CodeTextEditor: View {
    @Binding var text: String
    let minHeight: CGFloat
    let placeholder: String?
    let accessibilityLabel: String

    public init(
        text: Binding<String>,
        minHeight: CGFloat = 60,
        placeholder: String? = nil,
        accessibilityLabel: String = ""
    ) {
        _text = text
        self.minHeight = minHeight
        self.placeholder = placeholder
        self.accessibilityLabel = accessibilityLabel
    }

    public var body: some View {
        TextEditor(text: $text)
            .font(.callout.monospaced())
            .scrollContentBackground(.hidden)
            .autocorrectionDisabled(true)
            .padding(4)
            .frame(minHeight: minHeight)
            .overlay(alignment: .topLeading) {
                if text.isEmpty, let placeholder {
                    Text(placeholder)
                        .font(.callout.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(accessibilityLabel)
    }
}

/// A monospaced single-line text field configured for identifiers, refs, and command
/// arguments: autocorrection disabled.
public struct CodeTextField: View {
    let placeholder: String
    @Binding var text: String
    let accessibilityLabel: String
    let onSubmit: (() -> Void)?

    public init(
        _ placeholder: String,
        text: Binding<String>,
        accessibilityLabel: String? = nil,
        onSubmit: (() -> Void)? = nil
    ) {
        self.placeholder = placeholder
        _text = text
        self.accessibilityLabel = accessibilityLabel ?? placeholder
        self.onSubmit = onSubmit
    }

    public var body: some View {
        // the placeholder its prompt, its title only said (a form draws a title as a label)
        TextField(accessibilityLabel, text: $text, prompt: placeholder.isEmpty ? nil : Text(placeholder))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .font(.callout.monospaced())
            .autocorrectionDisabled(true)
            .accessibilityLabel(accessibilityLabel)
            .onSubmit { onSubmit?() }
    }
}
#endif

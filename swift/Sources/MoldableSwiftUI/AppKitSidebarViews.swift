#if os(macOS)
import AppKit

// Native AppKit views for `MacSidebarController`: the toolbar-tracking sidebar container
// (pinning `NSSearchField` cleanly below the traffic lights above `NSScrollView`), and
// `SourceListRowCell` (`NSTableCellView` with `imageView` + `textField` so AppKit's
// `.sourceList` automatically tints icons and inverts text on selection).

@MainActor
final class SidebarContainerView: NSView {
    private let searchField: NSSearchField
    private let scrollView: NSScrollView
    private var searchTop: NSLayoutConstraint!
    private var scrollToSearch: NSLayoutConstraint!
    private var scrollToTop: NSLayoutConstraint!
    private var showsSearch = false
    private(set) var appliedTopInset: CGFloat = 0
    private var observation: NSKeyValueObservation?

    init(searchField: NSSearchField, scrollView: NSScrollView) {
        self.searchField = searchField
        self.scrollView = scrollView
        super.init(frame: .zero)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        addSubview(searchField)

        searchTop = searchField.topAnchor.constraint(equalTo: topAnchor, constant: 8)
        scrollToSearch = scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6)
        scrollToTop = scrollView.topAnchor.constraint(equalTo: topAnchor)

        NSLayoutConstraint.activate([
            searchTop,
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            scrollToTop,
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        searchField.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func setShowsSearch(_ show: Bool) {
        guard showsSearch != show else { return }
        showsSearch = show
        searchField.isHidden = !show
        scrollToTop.isActive = !show
        scrollToSearch.isActive = show
        appliedTopInset = 0
        syncTopInset()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observation = window?.observe(\.contentLayoutRect, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.syncTopInset() }
        }
        syncTopInset()
    }

    override func layout() {
        super.layout()
        syncTopInset()
    }

    func syncTopInset() {
        guard let window, bounds.height > 0 else { return }
        let rectInSelf = convert(window.contentLayoutRect, from: nil)
        let overlap = max(0, bounds.maxY - rectInSelf.maxY)
        if showsSearch {
            let barTop = overlap > 0 ? overlap + 4 : 8
            if abs(searchTop.constant - barTop) > 0.5 { searchTop.constant = barTop }
            if abs(appliedTopInset - 2) > 0.5 {
                appliedTopInset = 2
                scrollView.contentInsets = NSEdgeInsets(top: 2, left: 0, bottom: 8, right: 0)
            }
        } else {
            let target = overlap > 0 ? overlap + 6 : 8
            guard abs(target - appliedTopInset) > 0.5 else { return }
            let wasAtTop = scrollView.contentView.bounds.origin.y <= 2
            appliedTopInset = target
            scrollView.contentInsets = NSEdgeInsets(top: target, left: 0, bottom: 8, right: 0)
            if wasAtTop { scrollToTopInset() }
        }
    }

    func scrollToTopInset() {
        if bounds.height > 0 { syncTopInset() }
        guard appliedTopInset > 0 else { return }
        scrollView.documentView?.layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -appliedTopInset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

@MainActor
final class SourceListRowCell: NSTableCellView {
    private let iconView = NSImageView()
    private let primaryField = NSTextField(labelWithString: "")
    private let subtitleField = NSTextField(labelWithString: "")
    private let textStack = NSStackView()
    private let rowStack = NSStackView()

    init(id: NSUserInterfaceItemIdentifier, isHeader: Bool) {
        super.init(frame: .zero)
        identifier = id

        primaryField.lineBreakMode = .byTruncatingTail
        primaryField.maximumNumberOfLines = 1
        primaryField.allowsDefaultTighteningForTruncation = true

        subtitleField.lineBreakMode = .byTruncatingTail
        subtitleField.maximumNumberOfLines = 1
        subtitleField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.isHidden = true

        iconView.imageScaling = .scaleProportionallyDown
        iconView.symbolConfiguration = .init(textStyle: .body)
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.addArrangedSubview(primaryField)
        textStack.addArrangedSubview(subtitleField)

        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 6
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        if !isHeader { rowStack.addArrangedSubview(iconView) }
        rowStack.addArrangedSubview(textStack)
        addSubview(rowStack)

        self.textField = primaryField
        if !isHeader { self.imageView = iconView }

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 16),
            rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            rowStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            rowStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let selected = backgroundStyle == .emphasized
            subtitleField.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        }
    }

    func configureHeader(_ title: String) {
        iconView.isHidden = true
        subtitleField.isHidden = true
        primaryField.attributedStringValue = NSAttributedString(
            string: title,
            attributes: [.font: NSFont.preferredFont(forTextStyle: .subheadline)]
        )
        primaryField.textColor = .secondaryLabelColor
    }

    func configureStatus(_ message: String) {
        iconView.isHidden = true
        subtitleField.isHidden = true
        primaryField.attributedStringValue = NSAttributedString(
            string: message,
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]
        )
        primaryField.textColor = .secondaryLabelColor
    }

    func configure(title: NSAttributedString, subtitle: String?, symbol: String?) {
        primaryField.textColor = .labelColor
        primaryField.attributedStringValue = title
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            iconView.image = img
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
        if let subtitle, !subtitle.isEmpty {
            subtitleField.stringValue = subtitle
            subtitleField.isHidden = false
        } else {
            subtitleField.stringValue = ""
            subtitleField.isHidden = true
        }
    }
}

@MainActor
final class PaneOutlineCell: NSTableCellView {
    private weak var attachedView: NSView?

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func attach(hostView: NSView) {
        guard attachedView !== hostView || hostView.superview !== self else { return }
        hostView.removeFromSuperview()
        hostView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostView)
        NSLayoutConstraint.activate([
            hostView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            hostView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            hostView.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            hostView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
        attachedView = hostView
    }
}
#endif

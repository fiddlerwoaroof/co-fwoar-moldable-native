import Foundation
import MoldableCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

// The data a frame gives the platform's own window chrome (UIKit's split, navigation,
// search and bar controllers; AppKit's split controller, search field, source list and
// toolbar) — plain values and closures, never SwiftUI navigation or toolbar containers,
// so the session is the one source of state and each platform lays out its own controls
// according to its Human Interface Guidelines.

/// A key equivalent for an item of a frame's bar or menu.
public struct BarShortcut: Equatable, Sendable {
    public struct Modifiers: OptionSet, Equatable, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let command = Modifiers(rawValue: 1 << 0)
        public static let shift = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let control = Modifiers(rawValue: 1 << 3)
    }

    public var key: Character
    public var modifiers: Modifiers

    public init(_ key: Character, modifiers: Modifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }
}

/// An entry in a menu hung from a frame's bar.
public enum BarMenuEntry {
    case button(
        title: String,
        systemImage: String? = nil,
        enabled: Bool = true,
        key: BarShortcut? = nil,
        action: @MainActor () -> Void
    )
    case submenu(title: String, systemImage: String? = nil, items: [BarMenuEntry])
    case divider
}

/// A request to a model as a bar's item: a command's own view of itself in a toolbar
/// (co.fwoar.moldable.command-views — the designer's design-ask): a box to type it in, the
/// models to choose from, and a button that sends what was typed with the model chosen.
public struct BarAsk {
    public struct Model: Equatable, Sendable {
        public var id: String
        public var label: String
        public init(id: String, label: String) {
            self.id = id
            self.label = label
        }
    }

    public var placeholder: String
    public var models: [Model]
    /// The model chosen where nothing else has been.
    public var chosen: String?
    /// Whether a request is under way (nothing more is sent meanwhile).
    public var sending: Bool
    /// Why nothing may be asked, or nil where it may.
    public var refusal: String?
    public var send: @MainActor (_ request: String, _ model: String) -> Void

    public init(
        placeholder: String,
        models: [Model],
        chosen: String?,
        sending: Bool,
        refusal: String?,
        send: @escaping @MainActor (_ request: String, _ model: String) -> Void
    ) {
        self.placeholder = placeholder
        self.models = models
        self.chosen = chosen
        self.sending = sending
        self.refusal = refusal
        self.send = send
    }
}

/// One control in a frame's bar: a button, a pull-down menu, a status label, or a
/// request to a model.
public struct BarItem {
    public enum Placement: Equatable, Sendable {
        /// Leading navigation controls (Back and Forward on a Mac or iPad).
        case navigation
        /// Trailing primary actions in the top bar.
        case primary
        /// In the bottom toolbar on a compact iPhone; `.primary` elsewhere.
        case bottom
    }

    public enum Role {
        case action(@MainActor () -> Void)
        case menu([BarMenuEntry])
        case status
        case ask(BarAsk)
    }

    public var id: String
    public var title: String
    public var systemImage: String
    public var help: String?
    public var placement: Placement
    public var enabled: Bool
    public var key: BarShortcut?
    public var role: Role

    public init(
        id: String,
        title: String,
        systemImage: String,
        help: String? = nil,
        placement: Placement = .primary,
        enabled: Bool = true,
        key: BarShortcut? = nil,
        role: Role
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.help = help
        self.placement = placement
        self.enabled = enabled
        self.key = key
        self.role = role
    }

    public static func button(
        id: String,
        title: String,
        systemImage: String,
        help: String? = nil,
        placement: Placement = .primary,
        enabled: Bool = true,
        key: BarShortcut? = nil,
        action: @escaping @MainActor () -> Void
    ) -> BarItem {
        BarItem(
            id: id, title: title, systemImage: systemImage, help: help,
            placement: placement, enabled: enabled, key: key, role: .action(action)
        )
    }

    public static func menu(
        id: String,
        title: String,
        systemImage: String,
        help: String? = nil,
        placement: Placement = .primary,
        enabled: Bool = true,
        items: [BarMenuEntry]
    ) -> BarItem {
        BarItem(
            id: id, title: title, systemImage: systemImage, help: help,
            placement: placement, enabled: enabled, role: .menu(items)
        )
    }

    public static func status(id: String, title: String, systemImage: String) -> BarItem {
        BarItem(id: id, title: title, systemImage: systemImage, enabled: false, role: .status)
    }
}

/// A run of parts in a sidebar: either sections of navigable items (untitled top-level
/// destinations or titled collapsible drawers) or fallback custom panes.
enum SidebarBlock: Equatable {
    case panes([JSON])
    case sections([SidebarSection])

    @MainActor static func blocks(from aside: JSON?, manager: FrameManager) -> [SidebarBlock] {
        guard let aside else { return [] }
        return ExtractedSidebar.extract(from: aside, manager: manager).blocks
    }
}

/// What a frame's `<aside>` turns into for native sidebar chrome: its title, its native
/// search provider, and its list blocks (skipping empty behaviour/toggle panes).
@MainActor
struct ExtractedSidebar {
    var title: String?
    var search: SidebarSearch?
    var blocks: [SidebarBlock]

    static func extract(from aside: JSON, manager: FrameManager) -> ExtractedSidebar {
        var title: String?
        var search: SidebarSearch?
        var blocks: [SidebarBlock] = []
        var pendingPanes: [JSON] = []

        func flushPanes() {
            guard !pendingPanes.isEmpty else { return }
            blocks.append(.panes(pendingPanes))
            pendingPanes.removeAll()
        }

        for part in FrameParts.flattened(aside) {
            if part.kind == "behaviour" { continue }
            if let suppliedTitle = manager.sidebarTitle(for: part) {
                if title == nil { title = suppliedTitle }
                continue
            }
            if let suppliedSearch = manager.sidebarSearch(for: part) {
                if search == nil { search = suppliedSearch }
                continue
            }
            if let sections = manager.sidebar(for: part) {
                flushPanes()
                if !sections.isEmpty { blocks.append(.sections(sections)) }
                continue
            }
            pendingPanes.append(part)
        }
        flushPanes()
        return ExtractedSidebar(title: title, search: search, blocks: blocks)
    }
}

/// Decides when a compact split view advances to its detail column: once at launch when
/// `startsOnDetail` says so, and thereafter strictly when `navigation` changes — never on
/// redraws, scroll-heading updates, geometry changes, or background syncs.
struct ShellNavigationGate {
    private(set) var appliedNavigation: Int
    private(set) var openedInitially = false

    init(initialNavigation: Int) {
        self.appliedNavigation = initialNavigation
    }

    mutating func shouldShowDetailOnMount(startsOnDetail: Bool, currentNavigation: Int) -> Bool {
        appliedNavigation = currentNavigation
        guard !openedInitially else { return false }
        openedInitially = true
        return startsOnDetail
    }

    mutating func shouldAdvanceToDetail(for navigation: Int) -> Bool {
        guard navigation != appliedNavigation else { return false }
        appliedNavigation = navigation
        return true
    }
}

/// Everything the platform's split controller needs on each observation pass.
@MainActor
struct ShellConfiguration {
    let session: Session
    let manager: FrameManager
    let title: String
    let subtitle: String
    let sidebarTitle: String?
    let sidebarSearch: SidebarSearch?
    let sidebar: [SidebarBlock]?
    let shown: String?
    let navigation: Int
    let startsOnDetail: Bool
    let side: JSON?
    let pick: @MainActor (String) -> Void
    let bar: @MainActor (Bool) -> [BarItem]
    let detail: AnyView

    var ctx: PaneContext { PaneContext(session: session, manager: manager) }
    var hasSidebar: Bool { sidebar != nil }
}

extension SidebarItem {
    /// Converts Swift `AttributedString` inline Markdown intents (`.emphasized`,
    /// `.stronglyEmphasized`, `.code`) into platform font traits while leaving foreground
    /// color unset so native sidebar cells invert automatically when selected.
    func platformAttributedTitle() -> NSAttributedString {
        let out = NSMutableAttributedString()
        #if os(macOS)
        let base = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        for run in title.runs {
            let text = String(title[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            var font = base
            if intent.contains(.code) {
                font = NSFont.monospacedSystemFont(ofSize: base.pointSize * 0.92, weight: .regular)
            } else {
                if intent.contains(.emphasized) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                }
                if intent.contains(.stronglyEmphasized) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                }
            }
            out.append(NSAttributedString(string: text, attributes: [.font: font]))
        }
        #else
        let base = UIFont.preferredFont(forTextStyle: .body)
        for run in title.runs {
            let text = String(title[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            let font: UIFont
            if intent.contains(.code) {
                font = UIFont.monospacedSystemFont(ofSize: base.pointSize * 0.92, weight: .regular)
            } else {
                var traits: UIFontDescriptor.SymbolicTraits = []
                if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                if !traits.isEmpty, let desc = base.fontDescriptor.withSymbolicTraits(traits) {
                    font = UIFont(descriptor: desc, size: 0)
                } else {
                    font = base
                }
            }
            out.append(NSAttributedString(string: text, attributes: [.font: font]))
        }
        #endif
        return out
    }
}

/// Fallback container for custom non-list panes placed in a sidebar.
struct SidebarPanesStack: View {
    let panes: [JSON]
    let ctx: PaneContext
    var onHeightChange: (@MainActor (CGFloat) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(panes.enumerated()), id: \.offset) { _, part in
                ctx.draw(part)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            ceil(proxy.size.height)
        } action: { height in
            onHeightChange?(height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// What is complementary to the page (its table of contents, its note index), scrolled
/// inside the window's trailing inspector column or compact sheet.
struct SideRailScroll: View {
    let pane: JSON
    let ctx: PaneContext

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ctx.draw(pane)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.keepInSight) { id, anchor in
                    // (once what was drawn is laid out: a sheet just raised has not been)
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: anchor) }
                }
            }
        }
    }
}

extension EnvironmentValues {
    /// Brings a row of what is drawn beside the page (the rail, or the sheet that holds it
    /// on a phone) into sight in that scroll: `anchor` nil, by as little as shows it whole
    /// (nothing where it is in sight); else at that point of the scroll. What a part of the
    /// rail asks for to keep what it marks in sight — the heading index's row of the
    /// heading being read. Nil outside the rail.
    @Entry public var keepInSight: (@MainActor (_ id: String, _ anchor: UnitPoint?) -> Void)?
}

extension View {
    func shellSafeArea() -> some View {
        ignoresSafeArea()
    }
}

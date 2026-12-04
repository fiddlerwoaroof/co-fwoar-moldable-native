import MoldableCore
import SwiftUI

#if os(macOS)
import AppKit
#endif

/// An object on the screen, as the framework presents it. Which platform event makes
/// which gesture is this port's one table; what a gesture runs is the core's to decide,
/// by the object's type and the input context — never this view's:
///
/// | event | gesture |
/// |---|---|
/// | a click, a tap | `select` |
/// | ⌥-click (the Mac) | `describe` |
/// | a right click, a long press | `menu` (the context menu) |
/// | a click or tap where select does nothing | `menu`, as a popover: a finger's route |
/// | hovering (the Mac) | the pointer's line, as the tooltip |
///
/// While an argument is wanted (pointing), only what answers it is sensitive.
public struct PresentationView: View {
    public let presentation: JSON
    public let ctx: PaneContext
    @State private var menuShown = false

    public init(_ presentation: JSON, ctx: PaneContext) {
        self.presentation = presentation
        self.ctx = ctx
    }

    /// The gesture a click makes: ⌥ held makes it describe, on the Mac.
    @MainActor private static var clickGesture: String {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option) ? "describe" : "select"
        #else
        "select"
        #endif
    }

    public var body: some View {
        let session = ctx.session
        let selects = session.hit("select", on: presentation) != nil
        let menu = session.menu(for: presentation)
        let sensitive = selects || !menu.isEmpty
        Button {
            let gesture = Self.clickGesture
            if session.hit(gesture, on: presentation) != nil {
                Task { await session.gesture(gesture, on: presentation) }
            } else if !menu.isEmpty {
                menuShown = true
            }
        } label: {
            Text(presentation.presentationTitle)
                .underline(selects, color: .accentColor.opacity(0.4))
        }
        .buttonStyle(.plain)
        .fingerSized()
        .foregroundStyle(selects ? Color.accentColor : Color.primary)
        .disabled(!sensitive)
        .help(session.pointerLine(on: presentation) ?? presentation["type"]?.string ?? "")
        .contextMenu { MenuItems(items: menu, presentation: presentation, session: session) }
        .popover(isPresented: $menuShown) {
            VStack(alignment: .leading, spacing: 4) {
                MenuItems(items: menu, presentation: presentation, session: session) { menuShown = false }
                    .buttonStyle(.borderless)
                    .fingerSized()
            }
            .padding(10)
        }
        .accessibilityHint(session.pointerLine(on: presentation) ?? "")
        .accessibilityActions {
            MenuItems(items: menu, presentation: presentation, session: session)
        }
    }
}

/// A view that presents an object without being drawn as one (a document's heading,
/// its code, a table): the same gestures as `PresentationView` — select by a click or
/// tap where a translator offers one — on whatever the view draws.
///
/// Prose (a presentation that says "prose": text a reader reads and selects) leaves the
/// right click and the long press to the system, which selects and copies text with
/// them: its menu is a small button of its own, a visible control a finger reaches.
/// Anything else raises its menu by a right click or a long press.
struct Presenting: ViewModifier {
    let presentation: JSON
    let ctx: PaneContext

    func body(content: Content) -> some View {
        let session = ctx.session
        let selects = session.hit("select", on: presentation) != nil
        let menu = session.menu(for: presentation)
        let line = session.pointerLine(on: presentation) ?? ""
        let tapped =
            content
            .contentShape(Rectangle())
            // what is inside keeps its own gestures (selecting text) where select does nothing
            .simultaneousGesture(
                TapGesture().onEnded { Task { await session.gesture("select", on: presentation) } },
                including: selects ? .all : .subviews
            )
            .help(line)
            .accessibilityHint(line)
        if menu.isEmpty {
            tapped
        } else if presentation["prose"]?.bool == true {
            tapped
                .overlay(alignment: .topTrailing) {
                    Menu {
                        MenuItems(items: menu, presentation: presentation, session: session)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(presentation.presentationTitle): what can be done")
                    .padding(4)
                }
                .accessibilityActions { MenuItems(items: menu, presentation: presentation, session: session) }
        } else {
            tapped
                .contextMenu { MenuItems(items: menu, presentation: presentation, session: session) }
                .accessibilityActions { MenuItems(items: menu, presentation: presentation, session: session) }
        }
    }
}

extension View {
    /// Draw this as a presentation of an object, where there is one.
    @ViewBuilder
    public func presenting(_ presentation: JSON?, ctx: PaneContext) -> some View {
        if let presentation, presentation.isPresentation {
            modifier(Presenting(presentation: presentation, ctx: ctx))
        } else {
            self
        }
    }
}

/// A presentation inside a run of text (a link): as an address, its tap is the select
/// gesture on it (`MarkdownPane` opens these addresses through the session).
public enum PresentationLink {
    static let scheme = "moldable-present"

    public static func url(for presentation: JSON) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.path = presentation.serialized
        return parts.url
    }

    static func presentation(in url: URL) -> JSON? {
        guard url.scheme == scheme, let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path else {
            return nil
        }
        return try? JSON.parse(text)
    }
}

/// The entries of a presentation's menu, each running its command (or answering the
/// argument wanted) through the session.
struct MenuItems: View {
    let items: [JSON]
    let presentation: JSON
    let session: Session
    var chosen: () -> Void = {}

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            Button {
                chosen()
                Task { await session.choose(item, on: presentation) }
            } label: {
                if let gesture = item["gesture"]?.string {
                    Text("\(item["label"]?.string ?? "?")  (\(gesture))")
                } else {
                    Text(item["label"]?.string ?? "?")
                }
            }
        }
    }
}

/// While an argument is wanted: a line saying what to point at, with Cancel (Escape),
/// over the UI; or the sheet that asks for a value. Put on whatever draws a session.
struct InputContext: ViewModifier {
    let session: Session

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top) {
                if let wanted = session.wanted, !wanted.isValue {
                    HStack {
                        Image(systemName: "hand.point.up.left")
                        Text(wanted.prompt).font(.callout)
                        Spacer()
                        Button("Cancel") { session.cancelWanted() }
                            .keyboardShortcut(.cancelAction)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.tint.opacity(0.12))
                    .accessibilityElement(children: .combine)
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { session.asking != nil },
                    set: { if !$0 { session.cancelWanted() } })
            ) {
                if let asking = session.asking {
                    ValueSheet(asking: asking, session: session)
                }
            }
    }
}

/// The sheet that asks for a value a command wants: a field for it, accepted with
/// Return or the command's own name.
private struct ValueSheet: View {
    let asking: Wanted
    let session: Session
    @State private var text = ""

    var body: some View {
        let accept = { Task { await session.answer(value: text) } }
        Form {
            Section(asking.doc) {
                TextField(asking.arg, text: $text).onSubmit { accept() }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 320)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { session.cancelWanted() } }
            ToolbarItem(placement: .confirmationAction) { Button(asking.doc) { accept() } }
        }
    }
}

extension View {
    /// The input context drawn over a session's UI: what to point at, or the sheet that
    /// asks for a value.
    public func inputContext(_ session: Session) -> some View { modifier(InputContext(session: session)) }
}

/// One cell of a view's rows: an object presented, or a plain value as text.
struct Cell: View {
    let cell: JSON
    let ctx: PaneContext

    var body: some View {
        if cell.isPresentation {
            PresentationView(cell, ctx: ctx)
        } else {
            Text(cell.text).textSelection(.enabled)
        }
    }
}

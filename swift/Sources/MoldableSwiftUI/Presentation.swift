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
/// | dragged and let go on another presentation | `drop` (its translator: what is dragged, where) |
///
/// While an argument is wanted (pointing), only what answers it is sensitive.
public struct PresentationView: View {
    public let presentation: JSON
    public let ctx: PaneContext
    public let alignment: Alignment
    @State private var menuShown = false

    public init(_ presentation: JSON, ctx: PaneContext, alignment: Alignment = .leading) {
        self.presentation = presentation
        self.ctx = ctx
        self.alignment = alignment
    }

    /// The gesture a click makes: ⌥ held makes it describe, on the Mac.
    @MainActor static var clickGesture: String {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option) ? "describe" : "select"
        #else
        "select"
        #endif
    }

    public var body: some View {
        let session = ctx.session
        let answer = session.answer(for: presentation)
        let selects = answer.select != nil
        let menu = answer.menu
        let sensitive = selects || !menu.isEmpty
        // what is open in the next card, where this is drawn in a card
        let chosen = ctx.opened != nil && presentation["object"]?.string == ctx.opened
        Button {
            let gesture = Self.clickGesture
            if answer.hit(gesture) != nil {
                let given = ctx.given
                Task { await session.gesture(gesture, on: presentation, given: given) }
            } else if !menu.isEmpty {
                menuShown = true
            }
        } label: {
            Text(presentation.presentationTitle)
                // in a card every row leads on: the color says so, not a line under each
                .underline(selects && ctx.depth == nil, color: .accentColor.opacity(0.4))
        }
        .buttonStyle(.plain)
        .fingerSized(alignment: alignment)
        .foregroundStyle(chosen ? Color.primary : selects ? Color.accentColor : Color.primary)
        .fontWeight(chosen ? .semibold : nil)
        .padding(.horizontal, chosen ? 6 : 0)
        .padding(.vertical, chosen ? 2 : 0)
        .background {
            if chosen { RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.22)) }
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .disabled(!sensitive)
        // it can be dragged (to anything else, as its title); and dropped on, where a
        // drop translator says something may be
        .draggable(dragged())
        .modifier(DropTarget(presentation: presentation, ctx: ctx))
        .help(answer.line ?? presentation["type"]?.string ?? "")
        .contextMenu { MenuItems(items: menu, presentation: presentation, session: session, given: ctx.given) }
        .popover(isPresented: $menuShown) {
            VStack(alignment: .leading, spacing: 4) {
                MenuItems(items: menu, presentation: presentation, session: session, given: ctx.given) { menuShown = false }
                    .buttonStyle(.borderless)
                    .fingerSized()
            }
            .padding(10)
            // a few commands beside what was tapped, on a phone too (not a sheet with no way out)
            .presentationCompactAdaptation(.popover)
        }
        .accessibilityHint(answer.line ?? "")
        .accessibilityActions {
            MenuItems(items: menu, presentation: presentation, session: session, given: ctx.given)
        }
    }

    /// What is dragged: asked for as the drag begins, and what takes it asked then.
    private func dragged() -> PresentationItem {
        ctx.session.dragBegan(presentation)
        return PresentationItem(presentation)
    }
}

/// Where a tap selects what is drawn: a button to VoiceOver, its action the tap's.
/// Nothing is added where it does not (an element made of a view that holds the
/// platform's own controls is read through them).
struct SelectableToAccessibility: ViewModifier {
    let selects: Bool
    let presentation: JSON
    let ctx: PaneContext

    func body(content: Content) -> some View {
        // (on iOS: a touch screen's VoiceOver taps; the Mac's reads the menu's actions)
        #if os(iOS)
        if selects {
            content
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    let given = ctx.given
                    Task { await ctx.session.gesture("select", on: presentation, given: given) }
                }
        } else {
            content
        }
        #else
        content
        #endif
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
        let answer = session.answer(for: presentation)
        let selects = answer.select != nil
        let menu = answer.menu
        let line = answer.line ?? ""
        let tapped =
            content
            .contentShape(Rectangle())
            // what is inside keeps its own gestures (selecting text) where select does nothing
            .simultaneousGesture(
                TapGesture().onEnded {
                    let given = ctx.given
                    Task { await session.gesture("select", on: presentation, given: given) }
                },
                including: selects ? .all : .subviews
            )
            .help(line)
            .accessibilityHint(line)
            .modifier(SelectableToAccessibility(selects: selects, presentation: presentation, ctx: ctx))
        if menu.isEmpty {
            tapped
        } else if presentation["prose"]?.bool == true {
            // the menu's button beside the prose, never over its text
            // (its actions are the text's, never the row's: a row holding the menu's button
            // would be one element read through that button, whose label is the row's — on
            // the Mac, an accessibility client asking for it recursed without end)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                tapped.frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityActions { MenuItems(items: menu, presentation: presentation, session: session, given: ctx.given) }
                Menu {
                    MenuItems(items: menu, presentation: presentation, session: session, given: ctx.given)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .fingerSized()
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(presentation.presentationTitle): what can be done")
            }
        } else {
            tapped
                .contextMenu { MenuItems(items: menu, presentation: presentation, session: session, given: ctx.given) }
                .accessibilityActions { MenuItems(items: menu, presentation: presentation, session: session, given: ctx.given) }
        }
    }
}

/// The whole of what a view drew of an object: a presentation of it, under those inside
/// it (theirs is the innermost, and answers first). It answers where they do not: its
/// menu, something dropped on it, and — while an argument it can supply is wanted — a
/// click, outlined to say so. Otherwise a click on it does nothing and it is not dragged:
/// it is read, and its text selected.
struct Region: ViewModifier {
    let presentation: JSON
    let ctx: PaneContext
    @Environment(\.pointing) private var pointing

    func body(content: Content) -> some View {
        let session = ctx.session
        let answer = session.answer(for: presentation)
        let wanted = session.accepting != nil && answer.select != nil
        content
            .environment(\.pointing, pointing || wanted)
            .contentShape(Rectangle())
            .overlay {
                if wanted {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(
                        Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                    .padding(-6)  // (beside the words, not on them)
                    .allowsHitTesting(false)
                }
            }
            .gesture(
                TapGesture().onEnded {
                    let given = ctx.given
                    Task { await session.gesture("select", on: presentation, given: given) }
                },
                including: wanted ? .all : .subviews
            )
            .modifier(DropTarget(presentation: presentation, ctx: ctx))
            .contextMenu { MenuItems(items: answer.menu, presentation: presentation, session: session, given: ctx.given) }
    }
}

extension EnvironmentValues {
    /// Is what is drawn here part of something a click would answer with (`Region`)?
    @Entry var pointing = false
}

/// Text selected by dragging over it — but while a click on it answers a command:
/// selectable text keeps the click to itself.
private struct SelectableText: ViewModifier {
    @Environment(\.pointing) private var pointing

    func body(content: Content) -> some View {
        if pointing { content.textSelection(.disabled) } else { content.textSelection(.enabled) }
    }
}

public extension View {
    /// Let this text be selected, where a click on it is not an answer.
    func selectableText() -> some View { modifier(SelectableText()) }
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
    /// What the gesture's context says (the card it was raised in).
    var given: [String: JSON] = [:]
    var chosen: () -> Void = {}

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            Button {
                chosen()
                Task { await session.choose(item, on: presentation, given: given) }
            } label: {
                // the pointer's gesture said beside it on a Mac; a touch screen has no such
                // gestures to name (a tap is a tap)
                #if os(macOS)
                let gesture = item["gesture"]?.string
                #else
                let gesture: String? = nil
                #endif
                if let gesture {
                    Text("\(item["label"]?.string ?? "?")  (\(gesture))")
                } else {
                    Text(item["label"]?.string ?? "?")
                }
            }
        }
    }
}

/// A line floating over what scrolls under it, its words legible whatever that is: the
/// system's glass where it has it, else its thick material.
private struct FloatingBar: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if #available(macOS 26, iOS 26, *) {
            content
                .background(.background.opacity(0.6), in: shape)
                .glassEffect(.regular.tint(.accentColor.opacity(0.18)), in: shape)
        } else {
            content
                .background(.tint.opacity(0.12), in: shape)
                .background(.thickMaterial, in: shape)
                .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        }
    }
}

/// While a command lacks something: a line saying what to point at, with Name It…
/// (/: the object asked for in a sheet instead) and Cancel (Escape), over the UI; the sheet asking for its arguments; or its question. Put on
/// whatever draws a session.
struct InputContext: ViewModifier {
    let session: Session
    let manager: FrameManager

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top) {
                if let wanted = session.wanted {
                    HStack {
                        Image(systemName: "hand.point.up.left")
                        Text(wanted.prompt).font(.callout)
                        Spacer()
                        // (each button runs the command every table has for it, through
                        // the one loop: its effect is the session's)
                        // the last pointed at that can be one: offered, taken only when said
                        if let title = wanted.offeredTitle {
                            Button("Use \(title)") { Task { await session.run(["accept-default"]) } }
                                .keyboardShortcut(.defaultAction)
                        }
                        // an object not on the screen, or no pointer to hand: named in a sheet
                        if session.canNameWanted {
                            Button("Name It…") { Task { await session.run(["accept-name"]) } }
                                .keyboardShortcut("/", modifiers: [])
                        }
                        Button("Cancel") { Task { await session.run(["accept-cancel"]) } }
                            .keyboardShortcut(.cancelAction)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .modifier(FloatingBar())
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { session.asking != nil },
                    set: { if !$0 { session.cancelSheet() } })
            ) {
                if let asking = session.asking {
                    ArgumentsSheet(asking: asking, ctx: PaneContext(session: session, manager: manager))
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { session.paletteOpen },
                    set: { if !$0 { session.closePalette() } })
            ) {
                PaletteSheet(session: session)
            }
            .confirmationDialog(
                session.confirming?.question ?? "",
                isPresented: Binding(
                    get: { session.confirming != nil },
                    set: { if !$0 { session.cancelConfirming() } }),
                titleVisibility: .visible,
                presenting: session.confirming
            ) { confirming in
                Button(confirming.doc) { Task { await session.confirm() } }
                Button("Cancel", role: .cancel) { session.cancelConfirming() }
            } message: { confirming in
                Text(confirming.values.joined(separator: "\n"))
            }
    }
}

/// The sheet that asks for a command's arguments, all at once: the view that :accepts
/// the command, drawn as any pane tree is, or a field for each argument. Accepted with
/// Return or the command's own name; what it holds is read from the session.
private struct ArgumentsSheet: View {
    let asking: Asking
    let ctx: PaneContext

    var body: some View {
        let session = ctx.session
        let accept = { Task { await session.acceptSheet() } }
        NavigationStack {
            Form {
                if let root = asking.tree?.root {
                    if root.tag == "stack" || root.tag == "region" {
                        let rows = root.children.filter { $0.kind != "behaviour" }
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, child in
                            ctx.draw(child)
                        }
                    } else {
                        ctx.draw(root)
                    }
                } else {
                    Section(asking.doc) {
                        ForEach(asking.fields, id: \.arg) { field in
                            TextField(
                                field.arg,
                                text: Binding(
                                    get: { session.held(field.arg) ?? "" },
                                    set: { session.setLive(field.arg, $0) })
                            )
                            .onSubmit { accept() }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(asking.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { session.cancelSheet() } }
                ToolbarItem(placement: .confirmationAction) { Button(asking.doc) { accept() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360)
        #endif
    }
}

/// The palette: every command by name. A field, and under it the commands of the table
/// in force that what is typed finds (the command loop's list) — what each does, its
/// name, its key. Up and Down move a selection through the list (the loop's step);
/// one chosen, or Return for the row selected — the first of what was typed, until an
/// arrow moves it — is run as its menu item would run it; what it lacks is then asked
/// for as any command's is.
struct PaletteSheet: View {
    let session: Session
    @State private var text = ""
    /// The row the arrow keys are on (an index into what `text` finds): what Return runs.
    @State private var selected: Int?
    @FocusState private var typing: Bool

    var body: some View {
        let entries = session.paletteFound
        NavigationStack {
            VStack(spacing: 0) {
                TextField("A command's name, or what it does", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if !os(macOS)
                .textInputAutocapitalization(.never)
                    #endif
                    .focused($typing)
                    .onSubmit {
                        // (after the arrows pressed before it)
                        Task { await session.acceptPalette(text, selected: await session.inTurn { selected }) }
                    }
                    .onKeyPress(.downArrow) {
                        step(1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        step(-1)
                        return .handled
                    }
                    // what is typed selects the first it finds
                    .onChange(of: text) { _, now in
                        selected = now.trimmingCharacters(in: .whitespaces).isEmpty ? nil : 0
                    }
                    .task(id: Typed(text: text, table: session.commandTable, disabled: session.disabledCommands)) {
                        await session.find(text)
                    }
                    .padding()
                    .accessibilityLabel("Command")
                if entries.isEmpty {
                    Text("No command is called that").foregroundStyle(.secondary).padding()
                    Spacer()
                } else {
                    ScrollViewReader { scroll in
                        List {
                            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                                let name = entry["command"]?.string ?? ""
                                Button {
                                    Task { await session.runFromPalette(name) }
                                } label: {
                                    HStack {
                                        Text(entry["doc"]?.string ?? name)
                                        Spacer()
                                        Text(name).font(.caption.monospaced()).foregroundStyle(.secondary)
                                        if let key = entry["key"]?.string {
                                            Text(key).font(.caption.monospaced()).foregroundStyle(.secondary)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(index)
                                .listRowBackground(index == selected ? Color.accentColor.opacity(0.18) : nil)
                                .accessibilityAddTraits(index == selected ? .isSelected : [])
                            }
                        }
                        .onChange(of: selected) { _, now in
                            if let now { scroll.scrollTo(now) }
                        }
                    }
                }
            }
            .navigationTitle("Commands")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { session.closePalette() } }
            }
        }
        .onAppear { typing = true }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 420)
        #endif
    }

    /// What the list is found by.
    private struct Typed: Equatable {
        let text: String
        let table: JSON?
        let disabled: Set<String>
    }

    private func step(_ by: Int) {
        Task { await session.inTurn { selected = await session.paletteStep(text, selected: selected, by: by) } }
    }
}

extension View {
    /// The input context drawn over a session's UI: what to point at, the sheet asking
    /// for a command's arguments, or its question. `manager` draws the accepting view.
    public func inputContext(_ session: Session, manager: FrameManager? = nil) -> some View {
        let manager = manager ?? .standard()
        // (and an object described: the sheet the session's `describe` raises)
        return modifier(InputContext(session: session, manager: manager))
            .modifier(Describing(session: session, manager: manager))
            // (and a view being molded: the designer over what is shown)
            .modifier(Molding(session: session, manager: manager))
    }
}

/// One cell of a view's rows: an object presented, or a plain value as text.
struct Cell: View {
    let cell: JSON
    let ctx: PaneContext

    var body: some View {
        if let view = cell["pane"] {
            // a cell shown by a view of its type (the table's :views) is that view's pane
            ctx.draw(view)
        } else if cell.isPresentation {
            PresentationView(cell, ctx: ctx)
        } else {
            Text(cell.text).selectableText()
        }
    }
}

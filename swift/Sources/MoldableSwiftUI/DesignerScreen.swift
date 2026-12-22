import MoldableCore
import SwiftUI
import UniformTypeIdentifiers

// The designer on iOS and iPadOS: the platform's own split view — the outline its sidebar, the
// working copy drawn its detail, the properties its inspector (a column on an iPad, a sheet on
// a phone) — with its bar the navigation bar's items and, on a phone, the bottom toolbar, filled
// from the command table in force (`Designer.barItems`). On a phone it opens on the canvas, the
// outline a step back. A row of the outline is dragged onto another where the core says it
// can go, and a component from the library; a request to a model is a sheet that shows the
// models first, the default chosen. Done asks about what is not saved, as a document does.
// What any of it does is the core's, as on the Mac (DesignerWindow.swift): it is drawn from
// `Designer.shown`, and every control runs the command the core names.
//
// It is written for iOS, and builds on the Mac only so that its tests can draw it there.

struct DesignerScreen: View {
    let designer: Designer
    let manager: FrameManager
    /// The designer is left: what is shown is to be drawn again.
    var leave: () -> Void
    @State private var column = NavigationSplitViewColumn.detail
    @State private var showsLibrary = false
    @State private var asks = false
    @State private var leaving = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isCompact: Bool { sizeClass == .compact }
    #else
    private var isCompact: Bool { false }
    #endif

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            DesignerOutlineList(designer: designer, chosen: { column = .detail })
                .navigationTitle("Outline")
                .toolbar { if !isCompact { placing } }
        } detail: {
            DesignerCanvas(designer: designer, manager: manager)
                .navigationTitle(designer.title.isEmpty ? "Designer" : designer.title)
                #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { bar }
                .inspector(isPresented: propertiesShown) {
                    DesignerInspector(designer: designer, manager: manager)
                        .inspectorColumnWidth(min: 260, ideal: 320, max: 420)
                        #if os(iOS)
                    .presentationDetents([.medium, .large])
                        #endif
                }
        }
        .interactiveDismissDisabled(designer.isEdited)
        .confirmationDialog(
            "Do you want to save the changes made to “\(designer.title)”?", isPresented: $leaving, titleVisibility: .visible
        ) {
            if designer.enabled("designer-save") {
                Button("Save") { Task { if await designer.save() { leave() } } }
            }
            Button(designer.enabled("designer-save") ? "Don’t Save" : "Discard Changes", role: .destructive) { leave() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                designer.enabled("designer-save")
                    ? "Your changes will be lost if you don’t save them."
                    : "You aren’t allowed to save on this server, so your changes will be lost.")
        }
        .sheet(isPresented: $asks) {
            if let spec = designer.asking { DesignerAskSheet(spec: spec) }
        }
        .task(id: designer.isOpen) {
            // (a phone opens on the canvas: the properties are a sheet asked for, not one
            // over it at once)
            if isCompact, designer.isOpen, designer.showsProperties {
                await designer.run(["designer-hide-properties"])
            }
        }
    }

    /// Whether the inspector is shown: the designer's own state, changed by its commands — so
    /// the bar's Hide and Show Properties and a sheet swiped away say the same.
    private var propertiesShown: Binding<Bool> {
        Binding(
            get: { designer.showsProperties },
            set: { shown in
                guard shown != designer.showsProperties else { return }
                Task { await designer.run([.string(shown ? "designer-show-properties" : "designer-hide-properties")]) }
            })
    }

    /// Where a command of the bar goes: on a phone what edits the copy and the request to a
    /// model in the bottom toolbar, the rest in the navigation bar.
    private func placement(_ command: TableCommand) -> BarItem.Placement {
        isCompact && ["design-edits", "design-ask"].contains(command.toolbar ?? "") ? .bottom : .primary
    }

    @ToolbarContentBuilder
    private var bar: some ToolbarContent {
        let items = designer.barItems(placement: placement)
        ToolbarItem(placement: .cancellationAction) {
            Button("Done") { if designer.isEdited { leaving = true } else { leave() } }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            ForEach(items.filter { $0.placement == .primary }, id: \.id) { item($0) }
        }
        #if os(iOS)
        ToolbarItemGroup(placement: .bottomBar) {
            if isCompact {
                placingButtons
                Spacer()
                ForEach(items.filter { $0.placement == .bottom }, id: \.id) { item($0) }
            }
        }
        #endif
    }

    /// The buttons that place a component and take one away, under the outline where there
    /// is room for it beside the canvas.
    @ToolbarContentBuilder
    private var placing: some ToolbarContent {
        #if os(iOS)
        ToolbarItemGroup(placement: .bottomBar) {
            placingButtons
            Spacer()
        }
        #else
        ToolbarItemGroup(placement: .automatic) { placingButtons }
        #endif
    }

    @ViewBuilder
    private var placingButtons: some View {
        let palette = designer.shown["palette"] ?? [:]
        Button("Add a Component", systemImage: "plus") { showsLibrary = true }
            .disabled((palette["library"]?["rows"]?.array ?? []).isEmpty)
            .popover(isPresented: $showsLibrary) {
                DesignerLibrary(designer: designer, library: palette["library"] ?? [:])
                    .frame(minWidth: 320, minHeight: 420)
                    #if os(iOS)
                .presentationDetents([.medium, .large])
                    #endif
            }
        Button("Remove the Component", systemImage: "minus.circle", role: .destructive) {
            if let command = palette["remove"]?["activate"] { Task { await designer.run(command) } }
        }
        .disabled(palette["remove"]?["enabled"]?.bool != true)
    }

    /// A bar's item as the platform's: a button running its command, or the request to a
    /// model, which asks in a sheet. Disabled, it says why to a pointer and to VoiceOver; the
    /// sheet says why where nothing may be asked.
    @ViewBuilder
    private func item(_ item: BarItem) -> some View {
        switch item.role {
        case .action(let run):
            Button(item.title, systemImage: item.systemImage, action: run)
                .disabled(!item.enabled)
                .keyboardShortcut(Self.keys[item.id])
                .help(item.help ?? item.title)
                .accessibilityHint(item.help ?? "")
        case .ask(let spec):
            if spec.sending {
                ProgressView().accessibilityLabel("Asking the model")
            } else {
                // (opened all the same where it may not ask: the sheet says why, and Ask is disabled)
                Button(item.title, systemImage: item.systemImage) { asks = true }
                    .help(item.help ?? spec.placeholder)
                    .accessibilityHint(item.help ?? "")
            }
        case .menu, .status:
            EmptyView()
        }
    }

    /// The keys a document's editor answers to on a keyboard, as the Mac's menus give them.
    static let keys: [String: KeyboardShortcut] = [
        "designer-undo": KeyboardShortcut("z"),
        "designer-redo": KeyboardShortcut("z", modifiers: [.command, .shift]),
        "designer-save": KeyboardShortcut("s"),
    ]
}

// MARK: - The outline

/// The outline of the layout as the platform's list: the row of the node selected chosen,
/// choosing one the gadget's command. A row that says what it holds can be dragged, and while
/// something is, a row lights where letting go on it does something the core says it does.
struct DesignerOutlineList: View {
    let designer: Designer
    /// A row was chosen: on a phone, the canvas is gone to.
    var chosen: () -> Void = {}

    var body: some View {
        let gadget = designer.shown["outline"]?["gadget"] ?? [:]
        let rows = DesignerOutlineRow.rows(gadget)
        List(
            selection: Binding<String?>(
                get: { gadget["value"]?.string },
                set: { id in
                    guard let id, id != gadget["value"]?.string, let command = gadget["value-changed"]?.array else { return }
                    chosen()
                    Task {
                        await designer.dragEnded()
                        await designer.run(.array(command + [.string(id)]))
                    }
                })
        ) {
            ForEach(rows) { row in
                DesignerOutlineRowView(row: row, designer: designer).tag(row.id as String?)
            }
        }
        .accessibilityLabel("Outline")
    }
}

private struct DesignerOutlineRowView: View {
    let row: DesignerOutlineRow
    let designer: Designer
    /// Where what is held would go, while it is over this row.
    @State private var over: JSON?
    @State private var height: CGFloat = 44

    var body: some View {
        HStack(spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title)
                    if !row.detail.isEmpty {
                        Text(row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } icon: {
                Image(systemName: row.symbol)
            }
        }
        .padding(.leading, CGFloat(row.depth) * 16)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            height = $0
        }
        .overlay(alignment: .top) {
            // (before the row: a line at its top edge; into it: the row outlined)
            if let over {
                if over["parent"]?.string == row.id {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 2)
                } else {
                    Rectangle().fill(.tint).frame(height: 2).padding(.leading, CGFloat(row.depth) * 16)
                }
            }
        }
        .modifier(Held(drag: row.drag, title: row.title, designer: designer))
        .onDrop(of: [.plainText], delegate: RowDrop(row: row, designer: designer, height: height, over: $over))
    }
}

/// Letting go on a row: near its top edge before it, else into it, as the core says each may
/// be — and nothing where it says neither.
private struct RowDrop: DropDelegate {
    let row: DesignerOutlineRow
    let designer: Designer
    let height: CGFloat
    @Binding var over: JSON?

    private func place(_ info: DropInfo) -> JSON? {
        row.place(among: designer.drops, nearTop: info.location.y < height / 3)
    }

    func validateDrop(info: DropInfo) -> Bool { place(info) != nil }
    func dropEntered(info: DropInfo) { over = place(info) }
    func dropExited(info: DropInfo) { over = nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        over = place(info)
        return DropProposal(operation: over == nil ? .forbidden : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        over = nil
        guard let command = place(info)?["command"] else { return false }
        Task { await designer.drop(command) }
        return true
    }
}

/// What a row holds where it is taken hold of: the core is told, so it can say where it
/// may be let go. A row that holds nothing is not dragged.
private struct Held: ViewModifier {
    let drag: JSON?
    let title: String
    let designer: Designer

    func body(content: Content) -> some View {
        if let drag {
            content.onDrag {
                Task { await designer.drag(drag) }
                return NSItemProvider(object: title as NSString)
            }
        } else {
            content
        }
    }
}

// MARK: - The library

/// The components there are, by kind, each with what it is for: tapped, one is placed where a
/// click on the browser's palette places it; dragged, it is let go in the outline.
struct DesignerLibrary: View {
    let designer: Designer
    let library: JSON
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array((library["rows"]?.array ?? []).enumerated()), id: \.offset) { _, kind in
                    Section(kind["title"]?.string ?? "") {
                        ForEach(Array((kind["children"]?.array ?? []).enumerated()), id: \.offset) { _, component in
                            row(component)
                        }
                    }
                }
            }
            .navigationTitle("Components")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func row(_ component: JSON) -> some View {
        let title = component["title"]?.string ?? ""
        return Button {
            guard let command = component["activate"] else { return }
            dismiss()
            Task { await designer.run(command) }
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let detail = component["detail"]?.string, !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
            } icon: {
                Image(systemName: component["symbol"]?.string ?? "square.dashed")
            }
        }
        .modifier(Held(drag: component["drag"].flatMap { $0.isNull ? nil : $0 }, title: title, designer: designer))
    }
}

// MARK: - Asking a model

/// A request to a model: the models offered first, the one the designer chose where nothing
/// else is — none is asked that was not shown — then the request, and Ask.
struct DesignerAskSheet: View {
    let spec: BarAsk
    @State private var model: String
    @State private var request = ""
    @Environment(\.dismiss) private var dismiss

    init(spec: BarAsk) {
        self.spec = spec
        _model = State(initialValue: spec.chosen ?? spec.models.first?.id ?? "")
    }

    /// Whether what is typed may be sent now.
    var maySend: Bool {
        spec.refusal == nil && !spec.sending && spec.models.contains { $0.id == model }
            && !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Model", selection: $model) {
                        ForEach(spec.models, id: \.id) { Text($0.label).tag($0.id) }
                    }
                } footer: {
                    Text(spec.refusal ?? "The request is sent to this model, and to no other.")
                }
                Section("Request") {
                    TextField(spec.placeholder, text: $request, axis: .vertical).lineLimit(3...8)
                }
            }
            .navigationTitle("Ask a Model")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ask") {
                        spec.send(request, model)
                        dismiss()
                    }
                    .disabled(!maySend)
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }
}

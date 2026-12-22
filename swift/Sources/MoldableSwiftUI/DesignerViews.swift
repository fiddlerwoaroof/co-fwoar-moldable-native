import MoldableCore
import SwiftUI

// What the designer shows beside its outline: the working copy drawn, and the properties of
// the node selected. Both are panes the core made (`Designer.shown`); which command a click
// or a changed value runs is said in them.

/// Where the nodes of a working copy are drawn, by their path.
struct DrawnPlaces: PreferenceKey {
    static let defaultValue: [JSON: Anchor<CGRect>] = [:]
    static func reduce(value: inout [JSON: Anchor<CGRect>], nextValue: () -> [JSON: Anchor<CGRect>]) {
        value.merge(nextValue()) { first, _ in first }
    }

    /// The node at a point: of those drawn there, the innermost.
    static func node(at point: CGPoint, among places: [JSON: CGRect]) -> JSON? {
        places.filter { $0.value.contains(point) }.max { ($0.key.array?.count ?? 0) < ($1.key.array?.count ?? 0) }?.key
    }
}

extension JSON {
    /// A node's path as a command is given it: its indexes, apart by commas.
    var pathKey: String { (array ?? []).map(\.text).joined(separator: ",") }
}

/// A node of a working copy on its canvas: as it is drawn — or, where it draws nothing, what
/// the core says is to be read in its place (`co.fwoar.moldable-native.designer/canvas`:
/// "placeholder", its "label" and whether it is "vacant"), so it can be seen and selected.
/// Of one the core could not tell of, what it came to is measured: no height or no width is
/// nothing drawn.
struct InItsPlace: View {
    let pane: JSON
    let made: AnyView

    var body: some View {
        let label = pane["placeholder"]?["label"]?.string ?? pane.tag
        if pane["placeholder"]?["vacant"]?.bool == true {
            Placeholder(label: label).frame(height: ElseLayout.height)
        } else {
            ElseLayout {
                made
                // (as large as it is placed: nothing, unless it is needed)
                GeometryReader { proxy in
                    if proxy.size.height > 0 { Placeholder(label: label) }
                }
            }
        }
    }
}

/// The quiet, labelled box read where a node draws nothing.
private struct Placeholder: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 5).strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
    }
}

/// Its first view; its last in its place where the first has no size.
private struct ElseLayout: Layout {
    static let height: CGFloat = 28
    static let leastWidth: CGFloat = 120

    /// What the first view is in a proposal: nil where that is nothing.
    private func own(_ proposal: ProposedViewSize, _ subviews: Subviews) -> CGSize? {
        guard subviews.count > 1 else { return nil }
        let size = subviews[0].sizeThatFits(proposal)
        // (none because it was offered none says nothing of it)
        let isNothing = (size.width <= 0 && proposal.width != 0) || (size.height <= 0 && proposal.height != 0)
        return isNothing ? nil : size
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if let size = own(proposal, subviews) { return size }
        // (asked how small it can be: what it can be read in, not nothing)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? Self.leastWidth * 2
        return CGSize(width: max(width, Self.leastWidth), height: Self.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let drawn = own(proposal, subviews) != nil
        for (i, view) in subviews.enumerated() {
            let isPlaceholder = i == subviews.count - 1
            view.place(at: bounds.origin, proposal: isPlaceholder == drawn ? .zero : drawn ? proposal : ProposedViewSize(bounds.size))
        }
    }
}

/// The working copy as it would be shown, as a picture: a click selects the node it is on,
/// and the node selected is outlined.
struct DesignerCanvas: View {
    let designer: Designer
    let manager: FrameManager
    /// The node last clicked here: it is in view already.
    @State private var clicked: JSON?

    var body: some View {
        VStack(spacing: 0) {
            if let proposal = designer.shown["proposal"], proposal != .null {
                proposed(proposal)
            }
            if let tree = designer.session.tree, let root = tree.root {
                ScrollViewReader { scroll in
                    ScrollView {
                        drawn(tree, root).padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // one chosen in the outline is brought into view
                    .onChange(of: designer.selected) { _, now in
                        if let now, now != clicked { withAnimation { scroll.scrollTo(now) } }
                        clicked = nil
                    }
                }
            } else if let failure = designer.failure {
                ContentUnavailableView {
                    Label("Couldn’t Open the Designer", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { Task { await designer.open() } }
                }
            } else if designer.isOpen, designer.drawings > 0 {
                ContentUnavailableView(
                    "Can’t Be Drawn Yet", systemImage: "rectangle.dashed", description: Text("The problems below are in the way."))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !designer.problems.isEmpty {
                said { DesignerProblems(problems: designer.problems) }
            } else if let complaint = designer.complaint, !complaint.isEmpty {
                said { Label(complaint, systemImage: "exclamationmark.triangle").lineLimit(3) }
            }
        }
        .background(.background)
    }

    /// A model's answer to the request in the bar, not yet taken: what it is, and Accept
    /// or Discard (design-accept, design-discard).
    private func proposed(_ proposal: JSON) -> some View {
        let model = proposal["model"]?.string ?? ""
        let count = Int(proposal["count"]?.number ?? 0)
        let problems = Int(proposal["problems"]?.number ?? 0)
        let what =
            "Proposed\(model.isEmpty ? "" : " by \(model)") — \(count) command\(count == 1 ? "" : "s")"
            + (problems > 0 ? ", leaving \(problems) problem\(problems == 1 ? "" : "s")" : "")
            + ". Accept it to make the change; the canvas then shows it."
        return VStack(spacing: 0) {
            HStack {
                Text(what).lineLimit(2)
                Spacer()
                Button("Discard") { Task { await designer.run([.string("design-discard")]) } }
                Button("Accept") { Task { await designer.run([.string("design-accept")]) } }
                    .keyboardShortcut(.defaultAction)
            }
            .font(.callout).padding(10)
            Divider()
        }
    }

    private func said(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            Divider()
            content().font(.callout).padding(10).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func drawn(_ tree: PaneTree, _ root: JSON) -> some View {
        var ctx = PaneContext(session: designer.session, manager: manager, drawn: DrawnUI(name: designer.title, tree: tree))
        ctx.saysPlaces = true
        return VStack(alignment: .leading, spacing: 14) {
            Text(tree.title).font(.largeTitle.bold())
            ctx.draw(root)
        }
        .allowsHitTesting(false)
        .overlayPreferenceValue(DrawnPlaces.self) { anchors in
            GeometryReader { proxy in
                let places = anchors.mapValues { proxy[$0] }
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { point in
                        guard let path = DrawnPlaces.node(at: point, among: places) else { return }
                        if path != designer.selected { clicked = path }
                        Task { await designer.run(["design-select", .string(path.pathKey)]) }
                    }
                    .accessibilityHidden(true)
                if let selected = designer.selected, let place = places[selected] {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(.tint, lineWidth: 2)
                        .frame(width: place.width + 8, height: place.height + 8)
                        .offset(x: place.minX - 4, y: place.minY - 4)
                        .allowsHitTesting(false)
                    // (where it is, to be scrolled to: an offset moves only what is drawn)
                    VStack(spacing: 0) {
                        Color.clear.frame(height: max(0, place.minY - 4))
                        Color.clear.frame(height: place.height + 8).id(selected)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

/// The working copy's problems, each where it is and what it is.
private struct DesignerProblems: View {
    let problems: [JSON]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                    Label {
                        VStack(alignment: .leading) {
                            Text(problem["message"]?.text ?? "")
                            if let path = problem["path"]?.text, !path.isEmpty {
                                Text(path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 110)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The node selected: what it is, and its properties, each edited by the gadget or the view
/// its kind of value has.
struct DesignerProperties: View {
    let designer: Designer
    let manager: FrameManager

    var body: some View {
        if let node = designer.properties {
            let (own, common) = (node["fields"]?.array ?? [], node["common"]?.array ?? [])
            Form {
                Section {
                    rows(own.isEmpty ? common : own)
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node["title"]?.string ?? "").font(.headline)
                        if let doc = node["doc"]?.string, !doc.isEmpty {
                            // (whole, however long: it is what the component is for)
                            Text(doc).font(.callout).foregroundStyle(.secondary).textCase(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if !own.isEmpty, !common.isEmpty { Section("Identity") { rows(common) } }
            }
            .formStyle(.grouped)
            // (another node's fields are other fields)
            .id(designer.selected)
        } else {
            ContentUnavailableView("No Selection", systemImage: "cursorarrow.rays")
        }
    }

    private func rows(_ fields: [JSON]) -> some View {
        ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
            PropertyRow(field: field, designer: designer, ctx: PaneContext(session: designer.session, manager: manager))
        }
    }
}

/// One property: its name, and what holds its value. Text is given when Return is pressed or
/// the field is left, a choice as it is made; a kind of value with a view of its own is
/// edited in that view.
private struct PropertyRow: View {
    let field: JSON
    let designer: Designer
    let ctx: PaneContext
    @FocusState private var focused: Bool

    private var name: String { field["name"]?.string ?? "" }
    private var pane: JSON { field["pane"] ?? .null }

    var body: some View {
        let holder = pane.children.first ?? .null
        Group {
            // (a field or a menu of the designer's own; else the view that edits the kind)
            if let gadget = holder["gadget"], let live = pane["edits"]?.string, gadget["live"]?.string == live {
                switch gadget["class"]?.string {
                case "option-pane": LabeledContent(name) { GadgetView(gadget, ctx: ctx) }
                case "text-area":
                    VStack(alignment: .leading) {
                        Text(name)
                        typed(gadget, live, axis: .vertical)
                    }
                default: LabeledContent(name) { typed(gadget, live, axis: .horizontal).multilineTextAlignment(.trailing) }
                }
            } else {
                VStack(alignment: .leading) {
                    Text(name)
                    EditPane(pane: pane, ctx: ctx)
                }
            }
        }
        .help(field["doc"]?.string ?? "")
    }

    private func typed(_ gadget: JSON, _ live: String, axis: Axis) -> some View {
        let text = Binding<String>(
            get: { ctx.session.held(live) ?? gadget["value"]?.text ?? "" }, set: { ctx.session.setLive(live, $0) })
        let hint = gadget["placeholder"]?.string ?? (field["required"]?.bool == true ? "Required" : "None")
        return TextField(name, text: text, prompt: Text(hint), axis: axis)
            .labelsHidden()
            .lineLimit(axis == .vertical ? 2...8 : 1...1)
            .focused($focused)
            .onSubmit { give(live) }
            .onChange(of: focused) { _, now in if !now { give(live) } }
    }

    private func give(_ live: String) { Task { await designer.give(live) } }
}

/// The properties' side: the pane chosen at its head, as an inspector's tabs are — the node
/// selected, the document's sources, its state and interaction, its text. Each pane is the
/// core's (`Designer.sources`, `state`, `text`); what a control does is the command its
/// gadget names.
struct DesignerInspector: View {
    let designer: Designer
    let manager: FrameManager

    var body: some View {
        let ctx = PaneContext(session: designer.session, manager: manager)
        VStack(spacing: 0) {
            DesignerTabs(designer: designer).padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            Group {
                switch designer.pane {
                case "sources": DesignerSources(designer: designer, ctx: ctx)
                case "state": DesignerState(designer: designer, ctx: ctx)
                case "edn": DesignerText(designer: designer, ctx: ctx)
                default: DesignerProperties(designer: designer, manager: manager)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The choice of pane, a segmented control: choosing one runs the command the tabs' gadget
/// names.
private struct DesignerTabs: View {
    let designer: Designer

    var body: some View {
        let gadget = Gadget(designer.tabs)
        let options = gadget.spec["options"]?.array ?? []
        Picker(
            "Pane",
            selection: Binding(
                get: { designer.pane },
                set: { chosen in
                    if let command = gadget.changed(to: chosen) { Task { await designer.run(command) } }
                })
        ) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let title = option["text"]?.text ?? ""
                // (an inspector's tabs are its symbols, as Xcode's are; the name is said and shown on hover)
                Label(title, systemImage: option["symbol"]?.string ?? "square").labelStyle(.iconOnly)
                    .help(title).accessibilityLabel(title)
                    .tag(option["value"]?.text ?? "")
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
    }
}

/// The document's sources: the one shown chosen in a menu (or a new one begun), its fields,
/// and Apply (Add) and Remove.
private struct DesignerSources: View {
    let designer: Designer
    let ctx: PaneContext

    var body: some View {
        let pane = designer.sources
        let list = pane["list"] ?? [:]
        let shown = pane["shown"]?.string
        Form {
            Section {
                Picker(
                    "Source",
                    selection: Binding(
                        get: { shown ?? "" },
                        set: { chosen in
                            let command = chosen.isEmpty ? pane["new"]?["activate"] : Gadget(list).changed(to: chosen)
                            if let command { Task { await designer.run(command) } }
                        })
                ) {
                    ForEach(Array((list["rows"]?.array ?? []).enumerated()), id: \.offset) { _, row in
                        Text(row["title"]?.text ?? "").tag(row["id"]?.text ?? "")
                    }
                    Divider()
                    Text("New Source").tag("")
                }
            } footer: {
                Text(pane["doc"]?.text ?? "").font(.footnote).foregroundStyle(.secondary)
            }
            Section(shown == nil ? "New Source" : "“\(shown ?? "")”") {
                ForEach(Array((pane["fields"]?.array ?? []).enumerated()), id: \.offset) { _, field in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(field["name"]?.text ?? "").font(.callout)
                        GadgetView(field["gadget"] ?? [:], ctx: ctx).labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                        if let doc = field["doc"]?.string, !doc.isEmpty {
                            Text(doc).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Section {
                HStack {
                    if let remove = pane["remove"] { GadgetView(remove, ctx: ctx) }
                    Spacer()
                    if let apply = pane["apply"] {
                        GadgetView(apply, ctx: ctx).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .formStyle(.grouped)
        // (another source's fields are other fields)
        .id(shown ?? "")
    }
}

/// The document's state: each slot, what it starts with, what it holds, and a new one; then
/// the parts of its interaction, each as EDN.
private struct DesignerState: View {
    let designer: Designer
    let ctx: PaneContext

    var body: some View {
        let pane = designer.state
        Form {
            Section {
                ForEach(Array((pane["slots"]?.array ?? []).enumerated()), id: \.offset) { _, slot in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(slot["slot"]?.text ?? "").font(.body.monospaced())
                            Spacer()
                            if let remove = slot["remove"] { DismissGadget(gadget: Gadget(remove), ctx: ctx, symbol: "minus.circle") }
                        }
                        LabeledContent("Starts with") {
                            GadgetView(slot["value"] ?? [:], ctx: ctx).labelsHidden().frame(maxWidth: .infinity)
                        }
                        if let type = slot["type"] {
                            GadgetView(type, label: "Holds", ctx: ctx)
                        } else if let holds = slot["holds"]?.string {
                            LabeledContent("Holds", value: holds.isEmpty ? "what the view presents" : holds)
                        }
                        if let given = slot["given"] {
                            HStack {
                                Text("Drawn here on \(given["object"]?.text ?? ""), the object it was opened on")
                                    .font(.footnote).foregroundStyle(.secondary)
                                Spacer()
                                if let keep = given["keep"] { GadgetView(keep, ctx: ctx) }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                HStack {
                    GadgetView(pane["add"]?["field"] ?? [:], ctx: ctx).labelsHidden()
                    GadgetView(pane["add"]?["button"] ?? [:], ctx: ctx)
                }
            } header: {
                Text("Slots")
            } footer: {
                Text(pane["doc"]?.text ?? "").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array((pane["keys"]?.array ?? []).enumerated()), id: \.offset) { _, part in
                Section {
                    GadgetView(part["gadget"] ?? [:], ctx: ctx).labelsHidden()
                } header: {
                    Text((part["key"]?.text ?? "").capitalized)
                } footer: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(part["doc"]?.text ?? "")
                        Text(part["hint"]?.text ?? "").font(.footnote.monospaced())
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The document's text, whole, to edit and apply: what the store finds wrong with it is said
/// under the canvas, and changes nothing.
private struct DesignerText: View {
    let designer: Designer
    let ctx: PaneContext

    var body: some View {
        let pane = designer.text
        ScrollView {
            VStack(alignment: .trailing, spacing: 10) {
                GadgetView(pane["gadget"] ?? [:], label: "The document, as EDN", ctx: ctx)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let apply = pane["apply"] {
                    GadgetView(apply, ctx: ctx).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
        }
    }
}

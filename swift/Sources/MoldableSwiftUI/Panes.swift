import MoldableCore
import SwiftUI

// The framework's components as SwiftUI views: what each abstract pane carries
// (co.fwoar.moldable.ui's :pane functions) drawn with the platform's own controls.

extension FrameManager {
    func registerStandardPanes() {
        // containers
        register("stack") { p, c in AnyView(StackPane(pane: p, ctx: c)) }
        register("region") { p, c in AnyView(StackPane(pane: p, ctx: c)) }
        register("row") { p, c in AnyView(RowPane(pane: p, ctx: c)) }
        register("markdown") { p, c in AnyView(MarkdownPane(pane: p, ctx: c)) }
        register("section") { p, c in AnyView(SectionPane(pane: p, ctx: c)) }
        // text
        register("heading") { p, _ in AnyView(HeadingPane(pane: p)) }
        register("text") { p, _ in
            AnyView(
                Text(p["text"]?.array?.map(\.text).joined(separator: " ") ?? "")
                    .frame(maxWidth: .infinity, alignment: .leading))
        }
        // views: one panel anatomy
        register("table") { p, c in AnyView(ViewFigure(pane: p, ctx: c) { TablePane(pane: p, ctx: c) }) }
        register("list") { p, c in AnyView(ViewFigure(pane: p, ctx: c) { ListPane(pane: p, ctx: c) }) }
        register("stat") { p, c in AnyView(ViewFigure(pane: p, ctx: c) { StatPane(pane: p) }) }
        register("choose") { p, c in AnyView(ViewFigure(pane: p, ctx: c) { ChoosePane(pane: p, ctx: c) }) }
        // controls
        register("value") { p, c in AnyView(ValuePane(pane: p, ctx: c)) }
        register("button") { p, c in AnyView(ButtonPane(pane: p, ctx: c)) }
        register("input") { p, c in AnyView(InputPane(pane: p, ctx: c)) }
        register("inspector") { p, c in AnyView(InspectorPane(pane: p, ctx: c)) }
        register("columns") { p, c in AnyView(ColumnsPane(pane: p, ctx: c)) }
        registerFramePanes()
    }
}

// MARK: containers

struct StackPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row: its children side by side in the proportions of `ratio`; where the box is
/// too narrow for them, one under another (adapting to its box, not the window).
struct RowPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        let weights = (pane["ratio"]?.array ?? []).compactMap(\.number)
        let children = Array(pane.children.enumerated())
        ViewThatFits(in: .horizontal) {
            RatioRow(weights: weights, spacing: 14, top: pane["align"]?.string != "stretch") {
                ForEach(children, id: \.offset) { _, child in ctx.draw(child) }
            }
            .frame(minWidth: CGFloat(children.count) * 220)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(children, id: \.offset) { _, child in ctx.draw(child) }
            }
        }
    }
}

/// Children side by side, each given a share of the width by its weight.
struct RatioRow: Layout {
    var weights: [Double]
    var spacing: CGFloat
    var top: Bool

    private func widths(_ total: CGFloat, _ n: Int) -> [CGFloat] {
        let w = (0..<n).map { $0 < weights.count && weights[$0] > 0 ? weights[$0] : 1 }
        let sum = w.reduce(0, +)
        let room = max(0, total - spacing * CGFloat(max(0, n - 1)))
        return w.map { room * CGFloat($0 / sum) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 800
        let ws = widths(total, subviews.count)
        let h = zip(subviews, ws).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: total, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ws = widths(bounds.width, subviews.count)
        var x = bounds.minX
        for (view, w) in zip(subviews, ws) {
            view.place(
                at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                proposal: ProposedViewSize(width: w, height: top ? nil : bounds.height))
            x += w + spacing
        }
    }
}

struct SectionPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        // a titled panel, as the views are (not a GroupBox: its own chrome differs by platform)
        VStack(alignment: .leading, spacing: 8) {
            Text(pane["title"]?.string ?? "").font(.headline).frame(height: 22)
            StackPane(pane: pane, ctx: ctx)
        }
        .padding(10)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
    }
}

struct HeadingPane: View {
    let pane: JSON
    var body: some View {
        let level = Int(pane["level"]?.number ?? 2)
        Text(pane["text"]?.array?.map(\.text).joined(separator: " ") ?? "")
            .font(level <= 2 ? .title2.bold() : level == 3 ? .title3.bold() : .headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: views

/// Every view's panel (the web's `view-figure`): a heading of fixed height saying
/// what the view is of — its title, else its source, and the slots that source
/// reads — a body, and the query line. A source still waiting for a slot, or whose
/// query failed, says so in the body.
struct ViewFigure<Content: View>: View {
    let pane: JSON
    let ctx: PaneContext
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(pane["title"]?.string ?? pane["source"]?["name"]?.string ?? pane.tag)
                    .font(.headline)
                ForEach(Array((pane["slots"]?.array ?? []).enumerated()), id: \.offset) { _, slot in
                    Text("\(slot["slot"]?.string ?? ""): \(slot["title"]?.string ?? slot["value"]?.text ?? "—")")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(.quaternary))
                }
                Spacer(minLength: 0)
            }
            .frame(height: 22)
            Group {
                if let waiting = pane["waiting"]?.array {
                    Text("waiting for \(waiting.map(\.text).joined(separator: ", "))").foregroundStyle(.secondary)
                } else if let error = pane["error"]?.string {
                    Text(error).foregroundStyle(.red).font(.callout.monospaced())
                } else {
                    content()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let query = pane["source"]?["query"]?.string {
                Text(query).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.tail)
                    .textSelection(.enabled)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
    }
}

struct TablePane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        let columns = pane["columns"]?.array ?? []
        let rows = pane["rows"]?.array ?? []
        if rows.isEmpty {
            Text("no results").foregroundStyle(.secondary)
        } else {
            // a grid where the box is wide enough for it; else a card per row (a phone)
            ViewThatFits(in: .horizontal) {
                grid(columns, rows).fixedSize(horizontal: true, vertical: false)
                cards(columns, rows)
            }
        }
    }

    private func cards(_ columns: [JSON], _ rows: [JSON]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let cells = row.array ?? []
                VStack(alignment: .leading, spacing: 2) {
                    if let head = cells.first { Cell(cell: head, ctx: ctx).font(.body.weight(.medium)) }
                    ForEach(Array(cells.dropFirst().enumerated()), id: \.offset) { i, cell in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(columns.indices.contains(i + 1) ? columns[i + 1].text : "").font(.caption).foregroundStyle(.secondary)
                            Cell(cell: cell, ctx: ctx)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(.background))
            }
        }
    }

    private func grid(_ columns: [JSON], _ rows: [JSON]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, c in
                    Text(c.text).font(.caption.bold()).foregroundStyle(.secondary)
                }
            }
            Divider()
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(Array((row.array ?? []).enumerated()), id: \.offset) { _, cell in Cell(cell: cell, ctx: ctx) }
                }
            }
        }
    }
}

struct ListPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        let items = pane["items"]?.array ?? []
        if items.isEmpty {
            Text("no results").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 6) {
                        Cell(cell: item["item"] ?? .null, ctx: ctx)
                        if let note = item["note"]?.array {
                            Text(note.map(\.text).joined(separator: " · ")).foregroundStyle(.secondary).font(.callout)
                        }
                    }
                }
            }
        }
    }
}

struct StatPane: View {
    let pane: JSON
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(pane["value"].map { $0.isNull ? "—" : $0.text } ?? "—").font(.system(size: 34, weight: .semibold).monospacedDigit())
            if let label = pane["label"]?.string { Text(label).foregroundStyle(.secondary) }
        }
    }
}

struct ChoosePane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        let options = pane["options"]?.array ?? []
        let command = pane["command"] ?? .null
        let selection = Binding<String>(
            get: { pane["selected"]?.string ?? "" },
            set: { value in
                if value.isEmpty, let slot = pane["slot"]?.string {
                    ctx.run(["clear-slot", .string(slot)])
                } else {
                    ctx.run(.array((command.array ?? []) + [.string(value)]))
                }
            })
        Picker(pane["label"]?.string ?? "", selection: selection) {
            Text("—").tag("")
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                Text(o["text"]?.string ?? "").tag(o["value"]?.string ?? "")
            }
        }
        .fixedSize()
    }
}

// MARK: controls

struct ValuePane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        HStack(spacing: 8) {
            if let label = pane["label"]?.string { Text(label).foregroundStyle(.secondary) }
            if let p = pane["presentation"], p.isPresentation {
                PresentationView(p, ctx: ctx)
            } else if let text = pane["text"]?.string, !text.isEmpty {
                Text(text)
            } else {
                Text(pane["empty"]?.string ?? "nothing yet").foregroundStyle(.tertiary)
            }
            if let clear = pane["clear"] {
                Button {
                    ctx.run(clear)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless).help("clear").accessibilityLabel("clear").fingerSized()
            }
        }
    }
}

struct ButtonPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        Button(pane["label"]?.string ?? "") { if let c = pane["command"] { ctx.run(c) } }
    }
}

/// A text field: what is typed goes to its command as a plain value (marked "=").
struct InputPane: View {
    let pane: JSON
    let ctx: PaneContext
    @State private var text: String?

    var body: some View {
        let shown = Binding<String>(get: { text ?? pane["text"]?.string ?? "" }, set: { text = $0 })
        let submit = {
            let typed = (text ?? pane["text"]?.string ?? "")
            let value = typed.hasPrefix("=") ? typed : "=" + typed
            ctx.run(.array((pane["command"]?.array ?? []) + [.string(value)]))
        }
        HStack {
            if let label = pane["label"]?.string { Text(label).foregroundStyle(.secondary) }
            if Int(pane["lines"]?.number ?? 1) > 1 {
                TextEditor(text: shown).font(.body.monospaced())
                    .frame(minHeight: CGFloat(pane["lines"]?.number ?? 3) * 18)
                Button("Set", action: submit)
            } else {
                TextField(pane["placeholder"]?.string ?? "", text: shown).textFieldStyle(.roundedBorder).onSubmit(submit)
            }
        }
    }
}

/// An object through every view that presents its type: one tab each, as a
/// segmented control; the view shown is a pane of its own.
struct InspectedObject: View {
    let inspecting: JSON
    let ctx: PaneContext
    @State private var tab = 0

    var body: some View {
        let views = inspecting["views"]?.array ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let object = inspecting["object"], object.isPresentation {
                    PresentationView(object, ctx: ctx).font(.headline)
                    Text(inspecting["type"]?.string ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
                } else {
                    Text("nothing called \(inspecting["ref"]?.string ?? "")").foregroundStyle(.secondary)
                }
            }
            if views.count > 1 {
                Picker("", selection: $tab) {
                    ForEach(Array(views.enumerated()), id: \.offset) { i, v in Text(v["title"]?.string ?? "").tag(i) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if views.indices.contains(tab), let pane = views[tab]["pane"] {
                ctx.draw(pane)
            }
        }
    }
}

struct InspectorPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = pane["title"]?.string {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    if let clear = pane["clear"] {
                        Button {
                            ctx.run(clear)
                        } label: {
                            Image(systemName: "xmark")
                        }.buttonStyle(.borderless).help("clear").fingerSized()
                    }
                }
            }
            if let inspecting = pane["inspecting"] {
                InspectedObject(inspecting: inspecting, ctx: ctx).id(inspecting["ref"]?.string)
            } else {
                Text(pane["empty"]?.string ?? "").foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
    }
}

/// A drill-down: a pane per object on the path, left to right, each closed with
/// the command it carries (which closes what it led to as well).
struct ColumnsPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        let panes = pane["panes"]?.array ?? []
        if panes.isEmpty {
            Text(pane["empty"]?.string ?? "").foregroundStyle(.secondary)
        } else {
            // side by side where they fit; else a stack: the last pane, and the way back
            ViewThatFits(in: .horizontal) {
                sideBySide(panes).frame(minWidth: CGFloat(panes.count) * 320)
                stacked(panes)
            }
        }
    }

    private func stacked(_ panes: [JSON]) -> some View {
        let last = panes[panes.count - 1]
        return VStack(alignment: .leading, spacing: 6) {
            if panes.count > 1, let back = last["close"] {
                Button {
                    ctx.run(back)
                } label: {
                    Label(panes[panes.count - 2]["object"]?.presentationTitle ?? "back", systemImage: "chevron.backward")
                }
                .buttonStyle(.borderless)
                .fingerSized()
            } else if let close = last["close"] {
                Button {
                    ctx.run(close)
                } label: {
                    Label("close", systemImage: "xmark")
                }.buttonStyle(.borderless).fingerSized()
            }
            InspectedObject(inspecting: last, ctx: ctx).id(last["ref"]?.string)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
    }

    private func sideBySide(_ panes: [JSON]) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(Array(panes.enumerated()), id: \.offset) { _, p in
                    VStack(alignment: .trailing, spacing: 4) {
                        if let close = p["close"] {
                            Button {
                                ctx.run(close)
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .buttonStyle(.borderless).help("close").fingerSized()
                        }
                        InspectedObject(inspecting: p, ctx: ctx).id(p["ref"]?.string)
                    }
                    .frame(width: 300, alignment: .topLeading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
                }
            }
        }
    }
}

extension View {
    /// A target a finger can hit: at least 44 points on a touch screen (the web's
    /// `pointer: coarse` rule); where there is a pointer, its whole box, not only the
    /// strokes of its text.
    public func fingerSized() -> some View {
        #if os(iOS)
        return self.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        #else
        return self.contentShape(Rectangle())
        #endif
    }
}

import MoldableCore
import SwiftUI

// The framework's screens that edit the graph — its attributes (`schema`), what it says
// of one object (`facts-of`) — and the box a query is written in (`query`), drawn with
// the platform's controls. What each does is a command its gadgets name; a form's
// button sends what its fields hold (`Gadget.sending`).

/// Rows of text, each with the button that takes it away where there is one, under
/// the columns' names; then the forms that add to them.
struct EditTablePane: View {
    let pane: JSON
    let ctx: PaneContext

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let empty = pane["empty"]?.string {
                Text(empty).foregroundStyle(.secondary)
            }
            if let ref = pane["ref"]?.string {
                HStack(spacing: 6) {
                    Text(ref).font(.callout.monospaced()).textSelection(.enabled)
                    if pane["exists"]?.bool == false {
                        Text("nothing is said of it yet").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            if let rows = pane["rows"]?.array, !rows.isEmpty {
                rowsView(rows)
            }
            ForEach(Array((pane["forms"]?.array ?? []).enumerated()), id: \.offset) { _, f in
                FormView(form: f, ctx: ctx)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rowsView(_ rows: [JSON]) -> some View {
        let columns = (pane["columns"]?.array ?? []).map(\.text)
        return Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, c in
                    Text(c).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                Color.clear.frame(width: 1, height: 1)
            }
            .padding(.bottom, 4)
            .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 1) }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(Array((row["cells"]?.array ?? []).enumerated()), id: \.offset) { i, cell in
                        Text(cell.text)
                            .font(i == 0 ? .callout.monospaced() : .callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: i == columns.count - 1 ? .infinity : nil, alignment: .leading)
                    }
                    if let remove = row["remove"] {
                        DismissGadget(gadget: Gadget(remove), ctx: ctx, symbol: "minus.circle")
                    } else {
                        Color.clear.frame(width: 1, height: 1)
                    }
                }
            }
        }
    }
}

/// A form: its fields, each a gadget holding what is put in it, and the button that
/// sends them.
public struct FormView: View {
    let form: JSON
    let ctx: PaneContext

    public init(form: JSON, ctx: PaneContext) {
        self.form = form
        self.ctx = ctx
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = form["title"]?.string { Text(title).font(.headline) }
            ForEach(Array((form["fields"]?.array ?? []).enumerated()), id: \.offset) { _, field in
                let g = Gadget(field)
                if g.kind == "toggle-button" {
                    GadgetView(field, ctx: ctx)
                } else if g.kind == "text-area" {
                    GadgetView(field, label: g.label, ctx: ctx)
                } else {
                    LabeledContent(g.label ?? "") { GadgetView(field, ctx: ctx) }
                }
            }
            if let send = form["send"] {
                Button(Gadget(send).label ?? "") { ctx.activate(Gadget(send)) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
    }
}

/// A query written and run: the application's examples in a menu (one chosen fills the
/// box and is answered), its box (run by its button: the slots are set, and the UI drawn
/// again), what it is given, the views its answer may be drawn in, and what the graph
/// answers in the view chosen.
struct QueryPane: View {
    let pane: JSON
    let ctx: PaneContext

    var body: some View {
        let views = (pane["views"]?.array ?? []).map(Gadget.init)
        VStack(alignment: .leading, spacing: 12) {
            if let presets = pane["presets"] { GadgetView(presets, label: presets["label"]?.string, ctx: ctx) }
            GadgetView(pane["gadget"] ?? .null, ctx: ctx)
            if let inputs = pane["inputs"]?.string {
                HStack(spacing: 6) {
                    Text("given").font(.caption).foregroundStyle(.secondary)
                    Text(inputs).font(.callout.monospaced()).textSelection(.enabled)
                    if let clear = pane["clear-inputs"] { DismissGadget(gadget: Gadget(clear), ctx: ctx) }
                }
            }
            if !views.isEmpty {
                // (the one shown is the one the pane marks active)
                let shown = views.firstIndex { $0.spec["active"]?.bool == true } ?? 0
                HStack {
                    let choose = Binding(get: { shown }, set: { at in if views.indices.contains(at) { ctx.activate(views[at]) } })
                    Picker("View", selection: choose) {
                        ForEach(Array(views.enumerated()), id: \.offset) { at, v in Text(v.label ?? "").tag(at) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    if let rows = pane["answer"]?["rows"]?.array {
                        Text("\(rows.count) row\(rows.count == 1 ? "" : "s")").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
            if let answer = pane["answer"] {
                if let error = answer["error"]?.string {
                    Text(error).foregroundStyle(.red).font(.callout.monospaced()).textSelection(.enabled)
                } else {
                    switch answer.tag {
                    case "graph": GraphPane(pane: answer, ctx: ctx)
                    case "timeline": TimelinePane(pane: answer, ctx: ctx)
                    case "tree": TreePane(pane: answer, ctx: ctx)
                    default: TablePane(pane: answer, ctx: ctx)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A sheet over the UI (`:dialog`), open while its slot holds a value; dismissing it
/// runs its `close` gadget.
struct DialogPane: View {
    let pane: JSON
    let ctx: PaneContext

    var body: some View {
        let presented = Binding<Bool>(
            get: { pane["open"]?.bool == true },
            set: { isOpen in
                if !isOpen, let close = pane["close"] { ctx.activate(Gadget(close)) }
            }
        )
        Color.clear.frame(width: 0, height: 0)
            .sheet(isPresented: presented) {
                NavigationStack {
                    ScrollView {
                        StackPane(pane: pane, ctx: ctx)
                            .padding(16)
                    }
                    .navigationTitle(pane["title"]?.string ?? "")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") {
                                if let close = pane["close"] { ctx.activate(Gadget(close)) }
                            }
                        }
                    }
                }
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 280)
                #endif
            }
    }
}

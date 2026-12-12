import MoldableCore
import SwiftUI
import UniformTypeIdentifiers

// Two gadgets of the framework's that were HTML only (`:grid`, `:import`'s file box):
// rows edited in place, and a file given to the server to keep.

/// What a grid gadget holds while it is shown: each row's cells as the text in their
/// boxes. What it *provides* — its rows as written, under its live name — is made of
/// them by the core (`Session.gridValue`, `co.fwoar.moldable.ui/grid-value`), as the
/// browser's script makes it of the page: nothing of how a cell is read is decided here.
public struct GridRows: Equatable {
    public let columns: JSON
    public var rows: [[String]]

    /// How many columns there are.
    public var width: Int { columns.array?.count ?? 0 }
    public var names: [String] { (columns.array ?? []).map { $0["name"]?.string ?? "" } }

    /// A gadget's rows as it was drawn: every row as wide as the columns.
    public init(_ gadget: Gadget) {
        columns = gadget.spec["columns"] ?? []
        let width = columns.array?.count ?? 0
        rows = (gadget.spec["rows"]?.array ?? []).map { row in
            let cells = (row.array ?? []).map(\.text)
            return Array((cells + Array(repeating: "", count: max(0, width - cells.count))).prefix(width))
        }
    }

    /// A row added at the end, its cells empty.
    public mutating func add() { rows.append(Array(repeating: "", count: width)) }

    /// A row taken out.
    public mutating func remove(_ at: Int) { if rows.indices.contains(at) { rows.remove(at: at) } }

    /// A cell's text changed.
    public mutating func set(_ row: Int, _ column: Int, _ text: String) {
        if rows.indices.contains(row), rows[row].indices.contains(column) { rows[row][column] = text }
    }
}

/// Rows to edit: a field in every cell, a button to take a row out and one to add one.
/// Every change puts the rows as written under the gadget's live name, where whatever
/// reads the grid — a sheet's command, a property being edited — finds them.
struct GridGadget: View {
    let gadget: Gadget
    let ctx: PaneContext
    @State private var held: GridRows?

    var body: some View {
        let grid = held ?? GridRows(gadget)
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    ForEach(Array(grid.names.enumerated()), id: \.offset) { _, name in
                        Text(name).font(.caption.bold()).foregroundStyle(.secondary)
                    }
                    Color.clear.frame(width: 1, height: 1)
                }
                ForEach(Array(grid.rows.enumerated()), id: \.offset) { r, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { c, _ in
                            // what a cell holds is code, a pattern or data: never corrected
                            CodeTextField(
                                "", text: cell(r, c), accessibilityLabel: "\(grid.names[safely: c] ?? "") \(r + 1)",
                                onSubmit: {}
                            )
                            .frame(minWidth: 80)
                        }
                        Button {
                            change { $0.remove(r) }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("take this row out")
                        .accessibilityLabel("take row \(r + 1) out")
                        .fingerSized()
                    }
                }
            }
            Button {
                change { $0.add() }
            } label: {
                Label("row", systemImage: "plus")
            }
            .fingerSized()
        }
    }

    private func cell(_ row: Int, _ column: Int) -> Binding<String> {
        Binding(
            get: { (held ?? GridRows(gadget)).rows[safely: row]?[safely: column] ?? "" },
            set: { text in change { $0.set(row, column, text) } })
    }

    /// The rows changed: kept here, and what they are as written kept by the session.
    private func change(_ edit: (inout GridRows) -> Void) {
        var grid = held ?? GridRows(gadget)
        edit(&grid)
        held = grid
        if let live = gadget.live, let written = ctx.session.gridValue(columns: grid.columns, rows: grid.rows) {
            ctx.session.setLive(live, written)
        }
    }
}

extension Array {
    fileprivate subscript(safely i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// A file given to the server to keep: a button that opens the platform's picker; the
/// file chosen is sent as it is, and the gadget's command run with the name it was kept
/// under (`Session.keep`).
struct FileGadget: View {
    let gadget: Gadget
    let ctx: PaneContext
    @State private var picking = false

    var body: some View {
        Button {
            picking = true
        } label: {
            Label(gadget.label ?? "Choose a file…", systemImage: "doc.badge.plus")
        }
        .fingerSized()
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result, let command = gadget.spec["file"] else { return }
            let session = ctx.session
            Task { await session.keep(fileAt: url, then: command) }
        }
    }
}

/// Files to give a command (`:files`): a button that opens the platform's picker for
/// several, and the files held listed under it. What is chosen is read now and held by
/// the session under the gadget's live name (`Session.hold`), which then holds their
/// names: a view that accepts a command reads them there, and the command's effect asks
/// the session for the files of those names. (There is no drop target: the picker is
/// the platform's way, a finger's included.)
struct FilesGadget: View {
    let gadget: Gadget
    let ctx: PaneContext
    @State private var picking = false

    var body: some View {
        let held = gadget.live.flatMap { ctx.session.heldFiles[$0] } ?? []
        VStack(alignment: .leading, spacing: 6) {
            Button {
                picking = true
            } label: {
                Label(gadget.spec["button"]?.string ?? "Choose files…", systemImage: "doc.badge.plus")
            }
            .fingerSized()
            .disabled(gadget.live == nil)
            ForEach(held, id: \.name) { file in
                Text("\(file.name) · \(max(1, (file.bytes.count + 1023) / 1024)) KB")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, let live = gadget.live else { return }
            let files: [HeldFile] = urls.compactMap { url in
                // a file outside the app's own is readable only while its scope is held
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return (try? Data(contentsOf: url)).map { HeldFile(name: url.lastPathComponent, bytes: $0) }
            }
            if !files.isEmpty { ctx.session.hold(files: files, under: live) }
        }
    }
}

/// A value asked for (`:acceptor`): the view that edits its kind — the pane's child, made
/// of gadgets that hold what they are given under the live name the pane says it
/// accepts — under its label. It runs nothing: what is chosen is read by whatever reads
/// that name (the button of the view it is in).
struct AcceptorPane: View {
    let pane: JSON
    let ctx: PaneContext

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let label = pane["label"]?.string { Text(label).font(.callout).foregroundStyle(.secondary) }
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Importing data (`:import`): the gadget that takes a file and, for the file its slot
/// holds, the mapping to correct — what each row is, named and called by; then for each
/// column whether it is kept, its attribute, how it is read — sent by one button, a
/// form's (`Gadget.sending`).
struct ImportPane: View {
    let pane: JSON
    let ctx: PaneContext

    var body: some View {
        if pane["unsupported"]?.bool == true {
            Text("data is not imported this way here").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if let choose = pane["choose"] { GadgetView(choose, ctx: ctx) }
                if let missing = pane["missing"]?.string {
                    Text("\(missing) is not here to import").foregroundStyle(.secondary)
                }
                if let file = pane["file"]?.string { mapping(file) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func mapping(_ file: String) -> some View {
        let count = pane["count"]?.number.map { Int($0) } ?? 0
        Text("\(file) · \(count) row\(count == 1 ? "" : "s")").font(.callout.monospaced()).textSelection(.enabled)
        ForEach(Array((pane["head"]?.array ?? []).enumerated()), id: \.offset) { _, field in
            LabeledContent(Gadget(field).label ?? "") { GadgetView(field, ctx: ctx) }
        }
        // a column of the file is a box of its own: no table is wide enough on a phone
        ForEach(Array((pane["columns"]?.array ?? []).enumerated()), id: \.offset) { _, column in
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(column["column"]?.string ?? "").font(.headline)
                    if let sample = column["sample"]?.string, !sample.isEmpty {
                        Text(sample).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                ForEach(Array((column["fields"]?.array ?? []).enumerated()), id: \.offset) { _, field in
                    let g = Gadget(field)
                    if g.kind == "toggle-button" {
                        GadgetView(field, ctx: ctx)
                    } else {
                        LabeledContent(g.label ?? "") { GadgetView(field, ctx: ctx) }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
        }
        if let send = pane["send"] {
            Button(Gadget(send).label ?? "Import") { ctx.activate(Gadget(send)) }
                .buttonStyle(.borderedProminent)
                .disabled(!ctx.enabled(Gadget(send)))
        }
    }
}

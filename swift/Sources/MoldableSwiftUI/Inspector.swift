import MoldableCore
import SwiftUI

// The inspector: an object through the views of its type, one worked out at a time.

/// An object through every view that presents its type: its name and type, a tab for
/// each view (a segmented control), and the view shown — a pane of its own. In a
/// column (`scrolls`) the name and the tabs stay put and the view scrolls under them.
struct InspectedObject: View {
    let inspecting: JSON
    let ctx: PaneContext
    var scrolls = false
    /// What closes it (a card's ✕), drawn beside its name.
    var close: JSON?
    @State private var tab = 0

    var body: some View {
        let views = inspecting["views"]?.array ?? []
        // where the document keeps which view is shown in a slot, a tab is a command
        // and only the view shown has a pane; otherwise the choice is this view's own
        let tabs = (inspecting["tabs"]?.array ?? []).map(Gadget.init)
        let shown = inspecting["shown"]?.number.map { Int($0) }
        let tab = shown ?? self.tab
        let selection = Binding(
            get: { tab },
            set: { at in
                if shown == nil { self.tab = at } else if tabs.indices.contains(at) { ctx.activate(tabs[at]) }
            })
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                // the view shown can be molded where it is: the designer over this UI
                // (only for a session that may design: a command not enabled is not offered)
                let design = (views.indices.contains(tab) ? views[tab]["design"].map(Gadget.init) : nil)
                    .flatMap { ctx.enabled($0) ? $0 : nil }
                // … and a new view made of this kind of thing, on this object
                let new = inspecting["new-view"].map(Gadget.init).flatMap { ctx.enabled($0) ? $0 : nil }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let object = inspecting["object"], object.isPresentation {
                        PresentationView(object, ctx: ctx).font(.title3.weight(.semibold)).lineLimit(2)
                        // (not where the presentation says it already: "type-said")
                        if let type = inspecting["type"]?.string, !type.isEmpty, inspecting["type-said"]?.bool != true {
                            Text(type).font(.caption).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(.quaternary))
                                .fixedSize()
                        }
                    } else {
                        Text("nothing called \(inspecting["ref"]?.string ?? "")").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let design { DismissGadget(gadget: design, ctx: ctx, symbol: "pencil").foregroundStyle(.secondary) }
                    if let new { DismissGadget(gadget: new, ctx: ctx, symbol: "plus").foregroundStyle(.secondary) }
                    if let close { DismissGadget(gadget: Gadget(close), ctx: ctx, symbol: "xmark.circle.fill").foregroundStyle(.secondary) }
                }
                if views.count > 1 { chooser(of: views, selection) }
            }
            .padding(scrolls ? 12 : 0)
            if scrolls { Divider() }
            if views.indices.contains(tab), views[tab]["pane"] != nil || views[tab]["pending"] != nil {
                if scrolls {
                    ScrollView(.vertical) {
                        view(views[tab]).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    view(views[tab]).padding(.top, 8)
                }
            } else if scrolls {
                Spacer(minLength: 0)
            }
        }
    }
}

extension InspectedObject {
    /// The views to choose from: segments where they all fit (smaller ones, if only those do), else a pop-up menu — never
    /// wider than where it stands, which would push the rest out of its column.
    private func chooser(of views: [JSON], _ selection: Binding<Int>) -> some View {
        let choice = Picker("View", selection: selection) {
            ForEach(Array(views.enumerated()), id: \.offset) { i, v in Text(v["title"]?.string ?? "").tag(i) }
        }
        .labelsHidden()
        return ViewThatFits(in: .horizontal) {
            choice.pickerStyle(.segmented).fixedSize()
            choice.pickerStyle(.segmented).controlSize(.small).fixedSize()
            choice.pickerStyle(.menu)
        }
    }

    /// A view: the pane it came with, or the one asked for now that it is chosen.
    @ViewBuilder fileprivate func view(_ entry: JSON) -> some View {
        if let pane = entry["pane"] {
            ctx.draw(pane)
        } else {
            PendingView(entry: entry, ctx: ctx).id(entry["pending"])
        }
    }
}

/// A view its inspector left pending: asked for (`Session.view`) when it is first shown,
/// and again when the UI around it is drawn again — what was drawn staying until the new
/// one comes. What went wrong is said, with a way to ask again.
struct PendingView: View {
    let entry: JSON
    let ctx: PaneContext
    @State private var pane: JSON?
    @State private var problem: String?
    @State private var asked = false
    @State private var retries = 0

    /// What it is asked for again for: another drawing of the UI, or a retry.
    private struct Asking: Hashable {
        var drawing: Int?
        var retries: Int
    }

    var body: some View {
        Group {
            if let pane {
                ctx.draw(pane)
            } else if let problem {
                VStack(alignment: .leading, spacing: 6) {
                    Text(problem).foregroundStyle(.secondary)
                    Button("Try Again") { retries += 1 }
                }
            } else if asked {
                Text("no such view").foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small).accessibilityLabel("Drawing the view")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: Asking(drawing: ctx.drawn == nil ? ctx.session.drawing : nil, retries: retries)) {
            do {
                let made = try await ctx.session.view(entry, in: ctx.drawn)
                guard !Task.isCancelled else { return }
                (pane, problem, asked) = (made, nil, true)
            } catch {
                guard !Task.isCancelled else { return }
                // (a drawing there already stays: what is wrong is said of the UI as a whole)
                problem = "Couldn't draw this view. \(plainly(error))"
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
                    if let clear = pane["clear"] { DismissGadget(gadget: Gadget(clear), ctx: ctx) }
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

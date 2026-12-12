import MoldableCore
import SwiftUI

// More ways to lay a document out (co.fwoar.moldable.ui, "more ways to lay out"): a panel
// framed as a view is, tiles, tabs, what folds away; and a rule, a link, and an object
// through one of its type's views. Each is drawn from what its pane carries; what a tab
// or a link does is the core's.

extension FrameManager {
    func registerLayoutPanes() {
        register("panel") { p, c in AnyView(SectionPane(pane: p, ctx: c)) }
        register("tiles") { p, c in AnyView(TilesPane(pane: p, ctx: c)) }
        register("tabs") { p, c in AnyView(TabsPane(pane: p, ctx: c)) }
        register("details") { p, c in AnyView(DetailsPane(pane: p, ctx: c)) }
        register("divider") { _, _ in AnyView(Divider()) }
        register("link") { p, c in AnyView(LinkPane(pane: p, ctx: c)) }
        register("object-view") { p, c in AnyView(ObjectViewPane(pane: p, ctx: c)) }
    }
}

/// Children as tiles of one width, as many to a line as there is room for; before
/// them a tile for each object of its source ("items"), by a view of its type.
struct TilesPane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16

    /// The least a tile is wide, in ems, by the size's name.
    static func least(_ size: String?) -> CGFloat {
        switch size {
        case "small": 8
        case "large": 22
        default: 14
        }
    }

    var body: some View {
        let least = Self.least(pane["size"]?.string) * em
        LazyVGrid(columns: [GridItem(.adaptive(minimum: least), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 14) {
            ForEach(Array((pane["items"]?.array ?? []).enumerated()), id: \.offset) { _, item in
                Group {
                    if let view = item["pane"] { ctx.draw(view) } else { Cell(cell: item["item"] ?? .null, ctx: ctx) }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in
                ctx.draw(child).frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Children one at a time: the one the core says is shown, under a tab for each. A tab
/// runs its command (which puts its title in the slot), and the tree comes back.
struct TabsPane: View {
    let pane: JSON
    let ctx: PaneContext

    var body: some View {
        let tabs = (pane["tabs"]?.array ?? []).map(Gadget.init)
        let shown = Int(pane["shown"]?.number ?? 0)
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: Binding(get: { shown }, set: { at in if tabs.indices.contains(at) { ctx.activate(tabs[at]) } })) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { at, tab in Text(tab.label ?? "").tag(at) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if pane.children.indices.contains(shown) { ctx.draw(pane.children[shown]) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Children folded away under a line that says what they are.
struct DetailsPane: View {
    let pane: JSON
    let ctx: PaneContext
    @State private var open: Bool?

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { open ?? (pane["open"]?.bool ?? false) }, set: { open = $0 })) {
            StackPane(pane: pane, ctx: ctx).padding(.top, 6)
        } label: {
            Text(pane["summary"]?.string ?? "").font(.headline).fingerSized(alignment: .leading)
        }
    }
}

/// A link followed through the application's routes — or several, one for each row of
/// the pane's source (`links`), each on a line of its own: a finger can take any of
/// them. Nothing is drawn where there is no address.
struct LinkPane: View {
    let pane: JSON
    let ctx: PaneContext

    /// The links a `:link` pane holds: its `links` where it has several, else its one
    /// `address` and `label` — none where the address is empty.
    static func links(of pane: JSON) -> [(address: String, label: String)] {
        let several = (pane["links"]?.array ?? []).map {
            (address: $0["address"]?.string ?? "", label: $0["label"]?.string ?? "")
        }
        let all = several.isEmpty ? [(address: pane["address"]?.string ?? "", label: pane["label"]?.string ?? "")] : several
        return all.filter { !$0.address.isEmpty }.map { ($0.address, $0.label.isEmpty ? $0.address : $0.label) }
    }

    var body: some View {
        let links = Self.links(of: pane)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                Button {
                    Task { _ = await ctx.session.follow(link.address) }
                } label: {
                    Text(link.label).foregroundStyle(.tint).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fingerSized(alignment: .leading)
            }
        }
    }
}

/// An object through the view of its type the document chose: that view's own pane.
struct ObjectViewPane: View {
    let pane: JSON
    let ctx: PaneContext

    var body: some View {
        if let view = pane["pane"] {
            ctx.draw(view)
        } else if let empty = pane["empty"]?.string {
            Text(empty).foregroundStyle(.secondary)
        }
    }
}

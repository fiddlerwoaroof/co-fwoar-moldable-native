import MoldableCore
import SwiftUI

// The semantic combinators (co.fwoar.moldable.layout): a document says what its parts are
// for — actions, a summary, parts read together, a collection and what is chosen from it,
// a form — and this port lays each out as the platform does. Nothing a pane carries says
// how wide a part is: that is decided here, from what the part is.

extension FrameManager {
    func registerSemanticPanes() {
        register("actions") { p, c in AnyView(ActionsPane(pane: p, ctx: c)) }
        register("summary") { p, c in AnyView(SummaryPane(pane: p, ctx: c)) }
        register("together") { p, c in AnyView(TogetherPane(pane: p, ctx: c)) }
        register("list-detail") { p, c in AnyView(ListDetailPane(pane: p, ctx: c)) }
        register("form") { p, c in AnyView(FormPane(pane: p, ctx: c)) }
    }
}

/// What can be done here, drawn as each platform draws a group of related actions
/// (facts#dc1408f0, facts#45b75575): bordered buttons in the document's order, the one the
/// group is for — its button's `:primary`, as the layout says, never its place — prominent.
/// On the Mac a row of push buttons that wraps where the box is narrow (as a sheet's or a
/// form's buttons stand; not a `ControlGroup`, which joins peer commands into one control
/// and has no principal one). On iOS a row that keeps what fits and puts the rest of its
/// buttons in a More menu at its end (`ViewThatFits`), the principal one always shown.
struct ActionsPane: View {
    let pane: JSON
    let ctx: PaneContext
    var body: some View {
        let layout = ActionsLayout(pane: pane)
        let label = pane["label"]?.string ?? "Actions"
        Group {
            #if os(iOS)
            ViewThatFits(in: .horizontal) {
                ForEach(Array(layout.keeping.reversed()), id: \.self) { k in
                    row(layout.row(keeping: k), label: label).fixedSize(horizontal: true, vertical: false)
                }
                // where even the principal one and the menu do not fit on a line: they wrap
                WrappingRow(spacing: 8) { items(layout.row(keeping: 0), label: label) }
            }
            #else
            WrappingRow(spacing: 8) { items(layout.row(keeping: layout.overflowable), label: label) }
            #endif
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private func row(_ split: ActionsLayout.Row, label: String) -> some View {
        HStack(spacing: 8) { items(split, label: label) }
    }

    @ViewBuilder private func items(_ split: ActionsLayout.Row, label: String) -> some View {
        ForEach(Array(split.inline.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
        if !split.overflow.isEmpty {
            Menu {
                ForEach(Array(split.overflow.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
            } label: {
                // (a glyph in a line of text, so the button is as tall as its neighbours)
                Text("\(Image(systemName: "ellipsis"))")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .accessibilityLabel("More: \(label)")
        }
    }
}

/// A group of actions as this port reads its pane (portable, so the Mac's tests hold it):
/// which of its parts may go into an overflow menu — its buttons that are not the group's
/// principal one (`:primary`, which the layout puts on the button) — and, keeping so many
/// of them in the row, what stays in the row and what goes in the menu. The row keeps the
/// document's order; what goes is taken from its end, as a bar's items overflow.
struct ActionsLayout {
    let pane: JSON
    init(pane: JSON) { self.pane = pane }

    /// What stands in the row, and what is in the menu at its end.
    struct Row: Equatable {
        let inline: [JSON]
        let overflow: [JSON]
    }

    /// Whether a part is a button that may go into the menu: a push-button that is not the
    /// principal one (anything else — a field, a menu of its own — stays where it is).
    static func overflows(_ part: JSON) -> Bool {
        part.tag == "button" && part["gadget"]?["class"]?.string == "push-button"
            && part["gadget"]?["primary"]?.bool != true
    }

    /// How many of its parts may go into the menu.
    var overflowable: Int { pane.children.filter(Self.overflows).count }

    /// The counts of such parts the row may keep, from none to all.
    var keeping: [Int] { Array(0...overflowable) }

    /// The row keeping the first `k` of the parts that may go: the rest in the menu.
    func row(keeping k: Int) -> Row {
        var inline: [JSON] = []
        var overflow: [JSON] = []
        var kept = 0
        for part in pane.children {
            if Self.overflows(part) {
                if kept < k { inline.append(part) } else { overflow.append(part) }
                kept += 1
            } else {
                inline.append(part)
            }
        }
        return Row(inline: inline, overflow: overflow)
    }
}

/// Figures about one object, read at a glance: a stat is its figure and what it counts,
/// with none of a view's chrome, as many to a line as there is room for.
struct SummaryPane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 7 * em), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 12) {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in
                // (a view made of one stat — a count — is its figure too)
                if let stat = Self.figure(child) { StatPane(pane: stat) } else { ctx.draw(child) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(pane["label"]?.string ?? "Summary")
    }

    /// The stat a part is, or the one stat it is made of.
    static func figure(_ part: JSON) -> JSON? {
        if part.tag == "stat" { return part }
        return part.children.count == 1 ? figure(part.children[0]) : nil
    }
}

/// How much of a line a part is given beside others, from what it is: what has columns
/// to show (a table, a tree, a graph, a timeline) twice what a list or a figure is.
func semanticWeight(_ part: JSON) -> Double {
    ["table", "tree", "graph", "timeline", "inspector", "object-view"].contains(part.tag) ? 2 : 1
}

/// Related parts read together: side by side where there is room, one after another
/// where there is not.
struct TogetherPane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16
    var body: some View {
        RatioRow(weights: pane.children.map(semanticWeight), spacing: 16, top: true, least: 14 * em) {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
        }
    }
}

/// A collection and what is chosen from it, laid out as the platform lays out a list and
/// its detail (facts#4759ddd1, facts#45b75575): where there is room — a Mac, an iPad in
/// regular width — as columns, the collection first and the narrower, the detail beside it
/// (a list-detail nested in a detail is one more column). Where there is not — an iPhone,
/// or an iPad's column too narrow for two — the collection alone fills the screen, and what
/// is chosen is the next level of the navigation: pushed, titled with the object, and put
/// away again on going back.
///
/// On the Mac the columns are split (`SplitColumns`): a divider between each the reader
/// drags, as a Mac app divides a list from its detail inside a window's content
/// (facts#dc1408f0). Not a `NavigationSplitView`, which is the window's own columns (its
/// sidebar, its toolbar) and cannot stand inside a pane of a page that scrolls. Where the
/// box is too narrow for each column its least, the detail stands under the collection, as
/// the row it replaces wrapped.
///
/// The push is how the iOS port shows the state: an inspector of the detail holding an
/// object (its slot set by the document's own translator or command, so in the address)
/// is what is pushed, and Back is the session's step back to the list's address
/// (`Session.goBack`), or — where the level came with the address — that inspector's
/// `close` (`clear-slot`) through the loop. Nothing here navigates on its own.
struct ListDetailPane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16
    @State private var width: CGFloat?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        let layout = ListDetailLayout(pane: pane)
        #if os(iOS)
        let arrangement = ListDetailLayout.arrangement(
            compactWidth: sizeClass == .compact, width: width, least: 16 * em, spacing: 20, canPush: true)
        #else
        let arrangement = ListDetailLayout.arrangement(
            compactWidth: false, width: width, least: 16 * em, spacing: 20, canPush: false, parts: pane.children.count)
        #endif
        Group {
            switch arrangement {
            case .columns:
                columns(layout)
            case .stacked:
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .push:
                #if os(iOS)
                VStack(alignment: .leading, spacing: 0) {
                    if let collection = layout.collection { ctx.draw(collection) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ListDetailPusher(level: layout.level, ctx: ctx))
                #else
                // (never: the Mac's navigation has no levels to push)
                columns(layout)
                #endif
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
    }

    @ViewBuilder private func columns(_ layout: ListDetailLayout) -> some View {
        #if os(macOS)
        SplitColumns(parts: (layout.collection.map { [$0] } ?? []) + layout.detail, ctx: ctx, least: 16 * em, total: width ?? 0)
        #else
        RatioRow(weights: [2, 3], spacing: 20, top: true, least: 16 * em) {
            ForEach(Array(pane.children.enumerated()), id: \.offset) { _, child in ctx.draw(child) }
        }
        #endif
    }
}

#if os(macOS)
/// Columns with a divider between each that the reader drags, as a Mac app divides a list
/// from its detail inside a window's content (the cursor a column-resize one over it, the
/// divider adjustable by assistive technology too). Drawn here, not by `HSplitView`: an
/// `NSSplitView` inside a page that scrolls is not placed where SwiftUI lays it out (it
/// covers what is above it), and it would take the page's whole height.
struct SplitColumns: View {
    let parts: [JSON]
    let ctx: PaneContext
    let least: CGFloat
    let total: CGFloat
    /// Each column's share of the width, once the reader has dragged a divider.
    @State private var dragged: [CGFloat]?
    @State private var start: [CGFloat]?
    private static let handle: CGFloat = 21

    var body: some View {
        let widths = SplitShares.widths(
            shares: dragged ?? SplitShares.initial(parts.count), total: total - Self.handle * CGFloat(max(parts.count - 1, 0)))
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                ctx.draw(part)
                    .frame(width: i < widths.count && total > 0 ? widths[i] : nil, alignment: .topLeading)
                    .frame(maxWidth: total > 0 ? nil : .infinity, alignment: .topLeading)
                if i < parts.count - 1 { divider(i) }
            }
        }
        // (the row as tall as its tallest column, so each divider runs its whole height)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func divider(_ i: Int) -> some View {
        let room = total - Self.handle * CGFloat(max(parts.count - 1, 0))
        let move = { (by: CGFloat) in
            let base = start ?? dragged ?? SplitShares.initial(parts.count)
            dragged = SplitShares.moved(base, divider: i, by: by, room: room, least: least)
        }
        return Divider()
            .frame(maxHeight: .infinity)
            .frame(width: Self.handle)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { drag in
                        if start == nil { start = dragged ?? SplitShares.initial(parts.count) }
                        move(drag.translation.width)
                    }
                    .onEnded { _ in start = nil }
            )
            .accessibilityElement()
            .accessibilityLabel("Divider")
            .accessibilityAdjustableAction { direction in
                start = nil
                move(direction == .increment ? room / 20 : -room / 20)
            }
    }
}
#endif

/// The shares of a split's width (portable, so the Mac's tests hold it): the collection
/// two parts, each column of the detail three, as the row it replaces gave them; a
/// divider dragged moves width between the two columns beside it, neither below its least.
enum SplitShares {
    static func initial(_ n: Int) -> [CGFloat] {
        guard n > 0 else { return [] }
        let parts: [CGFloat] = [2] + Array(repeating: 3, count: n - 1)
        let sum = parts.reduce(0, +)
        return parts.map { $0 / sum }
    }

    static func widths(shares: [CGFloat], total: CGFloat) -> [CGFloat] { shares.map { $0 * max(total, 0) } }

    static func moved(_ shares: [CGFloat], divider i: Int, by: CGFloat, room: CGFloat, least: CGFloat) -> [CGFloat] {
        guard room > 0, i + 1 < shares.count else { return shares }
        var out = shares
        let pair = shares[i] + shares[i + 1]
        let floor = min(least / room, pair / 2)
        let left = min(max(shares[i] + by / room, floor), pair - floor)
        out[i] = left
        out[i + 1] = pair - left
        return out
    }
}

/// What a list-detail is made of, as this port reads its pane (portable, so the Mac's
/// tests hold it): the collection, the detail, and the level the detail is when what is
/// chosen is shown as one.
struct ListDetailLayout {
    let pane: JSON
    init(pane: JSON) { self.pane = pane }

    /// How a list-detail stands: side by side, one under another, or its detail the next
    /// level.
    enum Arrangement: Equatable { case columns, stacked, push }

    /// Columns where there is room for two (each its least, the gap between); the next
    /// level where the window is compact or the box too narrow — where the port's
    /// navigation has levels (`canPush`: a navigation stack is there to push onto). Where
    /// it has none (the Mac), one under another where the box is too narrow for each of its
    /// `parts` a column its least.
    static func arrangement(
        compactWidth: Bool, width: CGFloat?, least: CGFloat, spacing: CGFloat, canPush: Bool, parts: Int = 2
    )
        -> Arrangement
    {
        guard canPush else {
            let n = CGFloat(max(parts, 2))
            if let width, width < n * least + (n - 1) * spacing { return .stacked }
            return .columns
        }
        if compactWidth { return .push }
        if let width, width < 2 * least + spacing { return .push }
        return .columns
    }

    /// What to choose from: the first child.
    var collection: JSON? { pane.children.first }

    /// What shows what is chosen: the rest.
    var detail: [JSON] { Array(pane.children.dropFirst()) }

    /// The detail as a level of its own, where something is chosen: nil while nothing is.
    var level: Level? {
        let holding = detail.flatMap(Self.inspectorsHolding)
        guard let first = holding.first, let inspecting = first["inspecting"] else { return nil }
        let object = inspecting["object"]
        let title = object.map { $0.isPresentation ? $0.presentationTitle : $0.text } ?? inspecting["ref"]?.string ?? ""
        return Level(
            key: holding.compactMap { $0["inspecting"]?["ref"]?.string }.joined(separator: "\n"),
            title: title,
            panes: detail,
            slots: holding.compactMap { $0["slot"]?.string },
            closes: holding.compactMap { $0["close"] })
    }

    /// The inspectors in a pane that hold an object, outermost first, in order — not those
    /// of a list-detail nested in it (that one is a level of its own).
    static func inspectorsHolding(_ pane: JSON) -> [JSON] {
        if pane.tag == "inspector" { return pane["inspecting"] != nil ? [pane] : [] }
        if pane.tag == "list-detail" { return [] }
        return pane.children.flatMap(inspectorsHolding)
    }

    /// The detail shown as the next level: what it is of (which object, or objects — a
    /// change of it is another level), its title, what is drawn in it, and what going back
    /// from it runs (each holding inspector's `close`).
    struct Level: Equatable {
        let key: String
        let title: String
        let panes: [JSON]
        /// The slots its inspectors show.
        let slots: [String]
        let closes: [JSON]
    }
}

/// What a list-detail shown as levels does as what is chosen changes, and on going back
/// (portable, so the Mac's tests hold it).
enum DetailLevelStep: Equatable {
    /// Push the level (animated unless it is there as the screen is first shown — an
    /// address followed, a state brought back).
    case push(animated: Bool)
    /// The level shown is drawn again (another drawing of the same object, or another
    /// object chosen while it is shown).
    case update
    /// Nothing is chosen any more: the level goes, nothing run.
    case pop
    case none

    static func next(shown: Bool, wanted: ListDetailLayout.Level?, appeared: Bool) -> DetailLevelStep {
        switch (shown, wanted) {
        case (false, .some): return .push(animated: appeared)
        case (true, .some): return .update
        case (true, .none): return .pop
        case (false, .none): return .none
        }
    }

    /// What going back from a level runs, through the loop, where the history does not
    /// take the item away: each `close` of what it shows.
    static func goingBack(from level: ListDetailLayout.Level) -> [Gadget] { level.closes.map(Gadget.init) }

    /// Whether going back from a level is a step back in the session's history: the
    /// address before this one is this UI's own (the same path — its query the state
    /// before the item was chosen). Not where the level came with the address (a deep
    /// link, a state brought back): a step back would leave the UI, not the item.
    static func backIsHistory(address: String?, back: [String]) -> Bool {
        func path(_ a: String) -> Substring { a.prefix { $0 != "?" && $0 != "#" } }
        guard let address, let before = back.last else { return false }
        return path(before) == path(address) && before != address
    }

    /// The person went back from a level (Back, the edge swipe): a step back in the
    /// history where that is what the level was (`Session.goBack`: the address without
    /// the item, its route run again with the query as the state); and where the slot is
    /// still set after — or there was no such step — each `close` through the loop.
    @MainActor
    static func wentBack(from level: ListDetailLayout.Level, in ctx: PaneContext) async {
        let session = ctx.session
        if backIsHistory(address: session.address, back: session.backList) { await session.goBack() }
        let held = level.slots.contains { slot in
            if let v = session.state[slot], v != .null { return true }
            return false
        }
        guard held else { return }
        for close in goingBack(from: level) {
            if let command = close.activation { await session.run(command) }
        }
    }
}

/// Values asked for together, one after another, at a width a form is read at.
/// Values asked for together, drawn as both platforms draw a form's section: one grouped
/// box, a row for each value with a separator between, and the form's actions — a group of
/// them among its parts — at its foot, below the box. Not SwiftUI's `Form`, which scrolls of
/// itself (a page scrolls already) and draws its rows as a list.
struct FormPane: View {
    let pane: JSON
    let ctx: PaneContext
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = 16
    var body: some View {
        let parts = FormLayout(pane: pane)
        VStack(alignment: .leading, spacing: 10) {
            if !parts.rows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(parts.rows.enumerated()), id: \.offset) { i, row in
                        if i > 0 { Divider() }
                        ctx.draw(row)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 9)
                            .padding(.horizontal, 12)
                    }
                }
                .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            ForEach(Array(parts.actions.enumerated()), id: \.offset) { _, actions in ctx.draw(actions) }
        }
        .frame(maxWidth: 36 * em, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(pane["label"]?.string ?? "")
    }
}

/// A form's parts as a section draws them (portable, so the Mac's tests hold it): the values
/// asked for, a row each, and the groups of actions that act on them, at the foot.
struct FormLayout {
    let rows: [JSON]
    let actions: [JSON]
    init(pane: JSON) {
        rows = pane.children.filter { $0.tag != "actions" }
        actions = pane.children.filter { $0.tag == "actions" }
    }
}

import SwiftUI

/// How wide things side by side are drawn: a table's columns, a drill-down's panes.
/// Numbers in, numbers out, so a port's views decide nothing of their own.
enum Widths {
    /// A table's columns in `room`: each as wide as what it holds needs (`natural`) and
    /// no wider; where that is too much, **the widest give way first**, none below its
    /// `least` -> nil where even those do not fit: such a table is drawn as stacked rows.
    static func columns(natural: [CGFloat], least: [CGFloat], room: CGFloat) -> [CGFloat]? {
        guard natural.reduce(0, +) > room else { return natural }
        let least = zip(natural, least).map { min($0, $1) }
        guard least.reduce(0, +) <= room else { return nil }
        // the width no column goes over, found by halving
        var low: CGFloat = 0
        var high = natural.max() ?? 0
        func held(_ most: CGFloat) -> [CGFloat] { zip(natural, least).map { max($1, min($0, most)) } }
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if held(mid).reduce(0, +) > room { high = mid } else { low = mid }
        }
        return held(low)
    }

    /// The panes of a drill-down in `room`: one a reader has sized is as they left it;
    /// the others share what is left, none narrower than `least` (then they scroll) nor
    /// wider than `most` (then room is left over).
    static func panes(set: [CGFloat?], room: CGFloat, least: CGFloat, most: CGFloat) -> [CGFloat] {
        let free = set.filter { $0 == nil }.count
        let left = room - set.compactMap { $0 }.reduce(0, +)
        let share = free == 0 ? 0 : min(most, max(least, left / CGFloat(free)))
        return set.map { min(room, $0 ?? share) }
    }
}

/// The widths a reader gave panes, by the kind of thing they show (a ticket's pane is as
/// wide as the last one was made), as the user defaults keep them: "ticket=420;work=380".
struct PaneWidths: RawRepresentable, Equatable {
    var byKind: [String: CGFloat] = [:]
    init() {}
    init?(rawValue: String) {
        for part in rawValue.split(separator: ";") {
            let at = part.split(separator: "=", maxSplits: 1)
            if at.count == 2, let width = Double(at[1]), width > 0 { byKind[String(at[0])] = width }
        }
    }
    var rawValue: String { byKind.sorted { $0.key < $1.key }.map { "\($0.key)=\(Int($0.value))" }.joined(separator: ";") }
}

/// The line between two panes, taken hold of to make the one before it wider or
/// narrower; pressed twice, the pane is as wide as it was worked out to be.
struct PaneEdge: View {
    let width: CGFloat
    let least: CGFloat
    let resize: (CGFloat?) -> Void
    @State private var from: CGFloat?

    var body: some View {
        Divider()
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = from ?? width
                        from = start
                        resize(max(least, start + drag.translation.width))
                    }
                    .onEnded { _ in from = nil }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { resize(nil) })
            #if os(macOS)
        .modifier(ResizePointer())
        .help("Drag to make the column wider or narrower; double-click to size it automatically")
            #endif
            .accessibilityElement()
            .accessibilityLabel("Column width")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in
                resize(max(least, width + (direction == .increment ? 40 : -40)))
            }
    }
}

#if os(macOS)
/// The pointer over a column's edge, as the system draws it.
private struct ResizePointer: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(.columnResize)
        } else {
            content.onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
        }
    }
}
#endif

import MoldableCore
import SwiftUI

/// A workflow's steps (co.fwoar.moldable.progress): a line each, in order, its state as
/// the core settled it — done, skipped, failed, running, awaiting (with what it waits
/// for), due, pending. The port draws what the pane says and decides nothing of it.
struct WorkflowPane: View {
    let pane: JSON
    var body: some View {
        if let problem = pane["problem"]?.string {
            Problem(text: problem)
        } else {
            let steps = pane["steps"]?.array ?? []
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                    let state = step["state"]?.string ?? ""
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: Self.symbol(state)).foregroundStyle(state == "pending" ? .secondary : .primary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step["label"]?.text ?? "")
                                .fontWeight(state == "awaiting" ? .semibold : .regular)
                                .strikethrough(state == "skipped")
                            HStack(spacing: 4) {
                                Text(state).font(.caption).foregroundStyle(.secondary)
                                if state == "awaiting", let awaits = step["awaits"]?.string, !awaits.isEmpty {
                                    Text("— \(awaits)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .opacity(state == "pending" ? 0.6 : 1)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    /// The mark of a step's state.
    static func symbol(_ state: String) -> String {
        switch state {
        case "done": "checkmark.circle.fill"
        case "skipped": "arrow.uturn.forward.circle"
        case "failed": "exclamationmark.triangle.fill"
        case "running", "due": "circle.dotted"
        case "awaiting": "hand.raised.circle"
        default: "circle"
        }
    }
}

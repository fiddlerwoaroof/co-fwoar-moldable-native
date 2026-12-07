import MoldableCore
import SwiftUI

// While the next screen is on its way the one shown is still the last one: it says
// nothing of the tap, and it can be tapped again as if it were current. So it is
// veiled — dimmed, a spinner over it, taps held off — from the moment another screen is
// asked for until it is drawn. The same screen drawn again (a tab chosen, a field
// changed) is veiled only once the wait is long enough to wonder about: a veil at every
// quick redraw would flicker.

/// A veil with a spinner over a view while its session fetches what replaces it.
struct LoadingVeil: ViewModifier {
    let session: Session
    /// Whether there is anything under the veil (with nothing, the view's own spinner
    /// says it is loading).
    let hasContent: Bool
    /// The wait has gone on long enough to veil a redraw of the same screen too.
    @State private var late = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How long the same screen's redraw may take before it is veiled.
    static let patience: Duration = .milliseconds(400)

    private var veiled: Bool { session.loading && hasContent && (session.arriving || late) }

    func body(content: Content) -> some View {
        content
            .overlay {
                if veiled {
                    ZStack {
                        // (a filled shape: it takes the taps meant for what is under it)
                        Rectangle().fill(.background.opacity(0.55))
                        ProgressView()
                            .controlSize(.large)
                            .padding(22)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .transition(.opacity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Loading")
                    .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: veiled)
            .task(id: session.loading) {
                late = false
                guard session.loading else { return }
                try? await Task.sleep(for: Self.patience)
                if !Task.isCancelled { late = session.loading }
            }
    }
}

extension View {
    /// Veils this view, with a spinner, while `session` fetches the screen that
    /// replaces what it shows.
    public func loadingVeil(_ session: Session, hasContent: Bool = true) -> some View {
        modifier(LoadingVeil(session: session, hasContent: hasContent))
    }
}

#if os(iOS)
import MoldableCore
import SwiftUI
import UIKit

// A list-detail's detail as the next level of UIKit's navigation (facts#4759ddd1,
// facts#45b75575): on an iPhone, or where an iPad's column has no room for two, the
// collection fills the screen and what is chosen is pushed onto the navigation controller
// the page is in (`UIKitDetailController`'s), titled with the object. Back pops it as UIKit
// pops any screen, and the session goes back with it (`Session.goBack`: the address
// without the item, its state without it) — or, where the level came with the address and
// there is no such step, the detail's `close` is run through the loop — so the slot is
// empty again and choosing the same item pushes again. What is pushed
// follows the state, never the other way: the level is there exactly while an inspector of
// the detail holds an object (`DetailLevelStep`).

/// An invisible controller behind the collection that keeps the detail's level in step
/// with what is chosen: it finds the navigation controller it is in and pushes, redraws
/// or pops the level as the pane tree changes.
struct ListDetailPusher: UIViewControllerRepresentable {
    let level: ListDetailLayout.Level?
    let ctx: PaneContext

    func makeUIViewController(context: Context) -> ListDetailPushController { ListDetailPushController() }

    func updateUIViewController(_ controller: ListDetailPushController, context: Context) {
        controller.want(level, ctx: ctx)
    }

    static func dismantleUIViewController(_ controller: ListDetailPushController, coordinator: ()) {
        // the list-detail is gone (another screen is shown): its level goes with it, nothing run
        controller.withdraw()
    }
}

/// The level pushed: the detail's panes in a scroll view, as the page is.
@MainActor
final class DetailLevelController: UIHostingController<AnyView> {
    /// Run when it is popped by the person (Back, the edge swipe), not by the state.
    var wentBack: (() -> Void)?
    /// Set before a pop the state asked for, so that no `close` is run for it.
    var withdrawing = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // (its commands are in the view: the bar below is the list's, and it has none here)
        navigationController?.setToolbarHidden(true, animated: animated)
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil, !withdrawing { wentBack?() }
    }
}

@MainActor
final class ListDetailPushController: UIViewController {
    private var wanted: ListDetailLayout.Level?
    private var ctx: PaneContext?
    private var pushed: DetailLevelController?
    private var appeared = false
    private var pending = false
    /// The level gone back from, until a drawing says its slot is empty: not pushed
    /// again by a drawing made before the `close` was run.
    private var wentBackFrom: String?

    override func loadView() {
        view = UIView()
        view.isUserInteractionEnabled = false
        view.isHidden = true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        schedule()
    }

    func want(_ level: ListDetailLayout.Level?, ctx: PaneContext) {
        wanted = level
        self.ctx = ctx
        schedule()
    }

    /// The list-detail is no longer drawn: its level is popped, nothing run.
    func withdraw() {
        wanted = nil
        guard let pushed else { return }
        pop(pushed, animated: true)
    }

    /// Kept in step after the drawing that asked: UIKit is not pushed onto during
    /// SwiftUI's update.
    private func schedule() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pending = false
            self.sync()
        }
    }

    /// The navigation controller to push onto: the one this collection is drawn in.
    private var navigation: UINavigationController? {
        var at: UIViewController? = parent
        while let c = at {
            if let nav = c.navigationController { return nav }
            at = c.parent
        }
        return nil
    }

    private func sync() {
        guard let nav = navigation, let ctx else { return }
        let shown = pushed.map { nav.viewControllers.contains($0) } ?? false
        if !shown { pushed = nil }
        if wentBackFrom != nil, wanted?.key != wentBackFrom { wentBackFrom = nil }
        let asked = wentBackFrom == nil ? wanted : nil
        switch DetailLevelStep.next(shown: shown, wanted: asked, appeared: appeared) {
        case .push(let animated):
            guard let level = asked else { return }
            let host = DetailLevelController(rootView: Self.content(level, ctx: ctx))
            host.navigationItem.title = level.title
            host.navigationItem.largeTitleDisplayMode = .never
            host.wentBack = wentBack(from: level, host: host, ctx: ctx)
            pushed = host
            // what is pushed goes on top of the screen this collection is in, above any
            // level nested in a detail of its own pushed earlier
            nav.pushViewController(host, animated: animated && view.window != nil)
        case .update:
            guard let level = asked, let host = pushed else { return }
            host.rootView = Self.content(level, ctx: ctx)
            if host.navigationItem.title != level.title { host.navigationItem.title = level.title }
            host.wentBack = wentBack(from: level, host: host, ctx: ctx)
        case .pop:
            if let host = pushed { pop(host, animated: true) }
        case .none:
            break
        }
        appeared = true
    }

    /// What the person's going back from a level does: the level is no longer shown, and
    /// the session goes back, or the detail's `close` is run (`DetailLevelStep.wentBack`).
    private func wentBack(from level: ListDetailLayout.Level, host: DetailLevelController, ctx: PaneContext) -> () -> Void {
        { [weak self, weak host] in
            guard let self, let host, self.pushed === host else { return }
            self.pushed = nil
            self.wentBackFrom = level.key
            Task { await DetailLevelStep.wentBack(from: level, in: ctx) }
        }
    }

    private func pop(_ host: DetailLevelController, animated: Bool) {
        host.withdrawing = true
        pushed = nil
        guard let nav = host.navigationController, let at = nav.viewControllers.firstIndex(of: host) else { return }
        // (and whatever was pushed above it: a level nested in its detail)
        if at > 0 { nav.popToViewController(nav.viewControllers[at - 1], animated: animated) }
    }

    private static func content(_ level: ListDetailLayout.Level, ctx: PaneContext) -> AnyView {
        AnyView(
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(level.panes.enumerated()), id: \.offset) { _, pane in ctx.draw(pane) }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(level.key))
    }
}
#endif

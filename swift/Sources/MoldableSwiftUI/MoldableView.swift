import MoldableCore
import SwiftUI

/// A moldable UI drawn natively: the session's pane tree, through a frame manager.
/// Its problems, if the document has any, are listed instead; what the session
/// could not do is said under it.
public struct MoldableView: View {
    let session: Session
    let manager: FrameManager
    @State private var places = PagePlaces()

    @MainActor public init(session: Session, manager: FrameManager? = nil) {
        self.session = session
        self.manager = manager ?? .standard()
    }

    public var body: some View {
        VStack(spacing: 0) {
            // what an address or a note points at is scrolled to once it is drawn
            ScrollViewReader { proxy in
                ScrollView {
                    MoldableContent(session: session, manager: manager).environment(\.pagePlaces, places).mainScroll(session)
                }
                .modifier(LetsGo(places: places))
                .onChange(of: session.pointings) { _, _ in
                    if let id = session.fragment { places.go(to: id, by: proxy, animation: .default) }
                }
                .onChange(of: session.tree) { _, _ in
                    if let id = session.fragment { places.go(to: id, by: proxy) }
                }
            }
            .loadingVeil(session, hasContent: session.tree != nil)
            if let changed = session.changed { ChangedBar(session: session, changed: changed) }
            if let note = session.outboxNote { OutboxBar(session: session, note: note) }
            if let notice = session.notice { NoticeBar(notice: notice, retry: session.retry) }
        }
        .inputContext(session, manager: manager)
    }
}

/// What `MoldableView` scrolls: the title, the problems, and the root pane drawn.
public struct MoldableContent: View {
    let session: Session
    let manager: FrameManager

    @MainActor public init(session: Session, manager: FrameManager? = nil) {
        self.session = session
        self.manager = manager ?? .standard()
    }

    public var body: some View {
        let ctx = PaneContext(session: session, manager: manager)
        VStack(alignment: .leading, spacing: 14) {
            if let tree = session.tree {
                Text(tree.title).font(.largeTitle.bold())
                if !tree.problems.isEmpty {
                    VStack(alignment: .leading) {
                        Text("This UI document has problems:").bold()
                        ForEach(Array(tree.problems.enumerated()), id: \.offset) { _, p in
                            Text("\(p["path"]?.array?.map(\.text).joined(separator: " ") ?? "") — \(p["message"]?.text ?? "")")
                                .font(.callout.monospaced())
                        }
                    }
                    .foregroundStyle(.red)
                }
                if let root = tree.root { ctx.draw(root).environment(\.proseIsShown, true) }
            } else if session.loading {
                ProgressView()
            } else {
                Text("Choose a UI").foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A server's UIs in a sidebar, the one chosen drawn beside it.
public struct MoldableBrowser: View {
    let session: Session
    let manager: FrameManager
    private let changeServer: (@MainActor () -> Void)?
    @State private var picks = 0
    @State private var pickingName: String?
    @State private var showingHTML = false
    @State private var leaving = false

    @MainActor public init(
        session: Session,
        manager: FrameManager? = nil,
        changeServer: (@MainActor () -> Void)? = nil
    ) {
        self.session = session
        self.manager = manager ?? .standard()
        self.changeServer = changeServer
    }

    @MainActor func barItems() -> [BarItem] {
        var bar: [BarItem] = []
        if session.offline {
            bar.append(.status(id: "offline", title: "Offline", systemImage: "icloud.slash"))
        }
        if session.cache != nil {
            bar.append(
                .button(
                    id: "sync",
                    title: "Copy for offline",
                    systemImage: "arrow.down.circle",
                    help: "Keep the graph and every UI on this device, to read without the server",
                    enabled: !session.offline
                ) { Task { await session.sync() } }
            )
        }
        if session.name != nil { bar.append(.htmlVersion(session: session) { showingHTML = true }) }
        if changeServer != nil {
            bar.append(.button(id: "moldable.server", title: "Change Server…", systemImage: "server.rack") { leaving = true })
        }
        return bar
    }

    public var body: some View {
        let items = session.uis.map { ui in
            SidebarItem(
                title: AttributedString(ui.title),
                subtitle: ui.doc.isEmpty ? nil : ui.doc,
                address: ui.name
            )
        }
        let session = self.session
        let config = ShellConfiguration(
            session: session,
            manager: manager,
            title: session.tree?.title ?? "Moldable",
            subtitle: session.offline ? "Offline" : "",
            sidebarTitle: "UIs",
            sidebarSearch: nil,
            sidebar: [.sections([SidebarSection(title: "", items: items)])],
            shown: session.name,
            navigation: session.navigation + picks,
            startsOnDetail: session.name != nil,
            side: nil,
            pick: { name in
                pickingName = name
                picks += 1
                Task { await session.show(name) }
            },
            bar: { _ in barItems() },
            detail: AnyView(MoldableView(session: session, manager: manager))
        )
        NativeShellHost(config: config)
            .shellSafeArea()
            .focusedSceneValue(\.moldableSession, session)
            .onChange(of: session.name) { old, next in
                if let next, next != old, next != pickingName { picks += 1 }
                pickingName = nil
            }
            .htmlVersion(isPresented: $showingHTML, session: session)
            .confirmationDialog("Open another server?", isPresented: $leaving, titleVisibility: .visible) {
                Button("Change Server") { changeServer?() }
                Button("Cancel", role: .cancel) {}
            }
            .task { await session.refreshListing() }
    }
}

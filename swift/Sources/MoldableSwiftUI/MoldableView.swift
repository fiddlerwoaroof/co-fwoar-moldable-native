import SwiftUI
import MoldableCore

/// A moldable UI drawn natively: the session's pane tree, through a frame manager.
/// Its problems, if the document has any, are listed instead; what the session
/// could not do is said under it.
public struct MoldableView: View {
    let session: Session
    let manager: FrameManager

    @MainActor public init(session: Session, manager: FrameManager? = nil) {
        self.session = session
        self.manager = manager ?? .standard()
    }

    public var body: some View {
        VStack(spacing: 0) {
            // what an address or a note points at is scrolled to once it is drawn
            ScrollViewReader { proxy in
                ScrollView {
                    MoldableContent(session: session, manager: manager)
                }
                .onChange(of: session.fragment) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .top) } } }
                .onChange(of: session.tree) { _, _ in
                    if let id = session.fragment { proxy.scrollTo(id, anchor: .top) }
                }
            }
            if let notice = session.notice {
                Divider()
                Text(notice).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            }
        }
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
                        if let root = tree.root { ctx.draw(root) }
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
    @State private var chosen: String?

    @MainActor public init(session: Session, manager: FrameManager? = nil) {
        self.session = session
        self.manager = manager ?? .standard()
    }

    public var body: some View {
        NavigationSplitView {
            List(session.uis, selection: $chosen) { ui in
                VStack(alignment: .leading) {
                    Text(ui.title)
                    if !ui.doc.isEmpty { Text(ui.doc).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
                .tag(ui.name)
            }
            .navigationTitle("UIs")
        } detail: {
            MoldableView(session: session, manager: manager)
                .toolbar {
                    if session.offline {
                        Label("Offline", systemImage: "icloud.slash").labelStyle(.titleAndIcon).foregroundStyle(.secondary)
                    }
                    if session.cache != nil {
                        Button {
                            Task { await session.sync() }
                        } label: {
                            Label("Copy for offline", systemImage: "arrow.down.circle")
                        }
                        .help("Keep the graph and every UI on this device, to read without the server")
                        .disabled(session.offline)
                    }
                }
        }
        .task { await session.refreshListing() }
        .onChange(of: chosen) { _, name in
            if let name { Task { await session.show(name) } }
        }
        .onChange(of: session.name) { _, name in chosen = name }
    }
}

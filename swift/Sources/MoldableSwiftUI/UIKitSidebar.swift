#if os(iOS)
import MoldableCore
import SwiftUI
import UIKit

// The sidebar on iOS and iPadOS following Apple's Human Interface Guidelines:
// - Large navigation title (`prefersLargeTitles`) with an integrated `UISearchController`
// - Top-level untitled `.sidebar` destination rows (with SF Symbols and active-route highlight)
// - Expandable `.sidebar` outline drawers using `UIListContentConfiguration.sidebarCell()`
//   so selected rows on iPadOS invert text/icon vibrancy automatically.

@MainActor
final class UIKitSidebarController: UIViewController, UICollectionViewDelegate {
    enum SectionID: Hashable {
        case panes(Int)
        case top(Int, Int)
        case drawer(Int, String)
    }

    enum RowID: Hashable {
        case panes(Int)
        case header(Int, String)
        case item(SectionID, SidebarItem)
    }

    fileprivate var collectionView: UICollectionView!
    fileprivate var dataSource: UICollectionViewDiffableDataSource<SectionID, RowID>!
    private let searchResults = UIKitSearchResultsController()
    private var searchController: UISearchController?
    private var searchSpec: SidebarSearch?
    private var searchTask: Task<Void, Never>?
    private var lastSearchedQuery = ""
    private var paneHosts: [Int: UIHostingController<AnyView>] = [:]
    private var paneHeights: [Int: CGFloat] = [:]
    private var pendingInvalidation = false
    private var lastBlocks: [SidebarBlock]?
    private var closed: Set<String> = []
    fileprivate var currentShown: String?
    fileprivate var isCollapsedSplit = false
    fileprivate let noticeHost = UIHostingController(rootView: AnyView(EmptyView()))
    fileprivate var collectionBottomToEdge: NSLayoutConstraint!
    fileprivate var collectionBottomToNotice: NSLayoutConstraint!
    private var pick: (@MainActor (String) -> Void)?
    private var ctx: PaneContext?

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.backButtonDisplayMode = .minimal
        searchResults.onPick = { [weak self] address in
            self?.searchController?.searchBar.resignFirstResponder()
            self?.pick?(address)
        }
        configureCollectionView()
        configureNoticeHost()
        configureDataSource()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationController?.setToolbarHidden(true, animated: animated)
    }

    func apply(config: ShellConfiguration, isCollapsed: Bool) {
        let blocks = config.sidebar ?? []
        let ctx = config.ctx
        self.ctx = ctx
        self.pick = config.pick
        self.currentShown = config.shown
        self.isCollapsedSplit = isCollapsed
        loadViewIfNeeded()

        let hasTitle = (config.sidebarTitle?.isEmpty == false)
        if navigationItem.title != config.sidebarTitle { navigationItem.title = config.sidebarTitle }
        navigationItem.largeTitleDisplayMode = hasTitle ? .always : .never
        navigationController?.navigationBar.prefersLargeTitles = hasTitle
        syncSearchController(spec: config.sidebarSearch)

        if lastBlocks != blocks {
            lastBlocks = blocks
            updatePaneHosts(blocks: blocks, ctx: ctx)
            reloadSnapshot(blocks: blocks)
        } else {
            refreshPaneHosts(blocks: blocks, ctx: ctx)
        }
        syncNotice(session: ctx.session, isCollapsed: isCollapsed)
        syncSelection(shown: config.shown, isCollapsed: isCollapsed)
    }

    private func syncSearchController(spec: SidebarSearch?) {
        searchSpec = spec
        if let spec {
            if searchController == nil {
                let sc = UISearchController(searchResultsController: searchResults)
                sc.obscuresBackgroundDuringPresentation = false
                sc.searchResultsUpdater = self
                sc.searchBar.delegate = self
                sc.searchBar.autocapitalizationType = .none
                sc.searchBar.autocorrectionType = .no
                searchController = sc
            }
            if searchController?.searchBar.placeholder != spec.placeholder {
                searchController?.searchBar.placeholder = spec.placeholder
            }
            if navigationItem.searchController !== searchController {
                navigationItem.searchController = searchController
                navigationItem.hidesSearchBarWhenScrolling = false
            }
        } else if navigationItem.searchController != nil {
            navigationItem.searchController = nil
        }
    }

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, env in
            guard let sectionID = self?.dataSource.sectionIdentifier(for: sectionIndex) else {
                return NSCollectionLayoutSection.list(using: .init(appearance: .sidebar), layoutEnvironment: env)
            }
            switch sectionID {
            case .panes(let idx):
                let height = max(44, self?.paneHeights[idx] ?? 120)
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(height))
                let item = NSCollectionLayoutItem(layoutSize: size)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
                let section = NSCollectionLayoutSection(group: group)
                section.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16)
                return section
            case .top:
                var listConfig = UICollectionLayoutListConfiguration(appearance: .sidebar)
                listConfig.showsSeparators = false
                return NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: env)
            case .drawer:
                var listConfig = UICollectionLayoutListConfiguration(appearance: .sidebar)
                listConfig.headerMode = .firstItemInSection
                return NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: env)
            }
        }
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        collectionView.allowsMultipleSelection = false
        view.addSubview(collectionView)
    }

    private func configureDataSource() {
        let paneReg = UICollectionView.CellRegistration<HostedPaneCell, Int> { [weak self] cell, _, blockIndex in
            guard let self, let host = self.paneHosts[blockIndex] else { return }
            cell.attach(host, to: self)
        }
        let headerReg = UICollectionView.CellRegistration<UICollectionViewListCell, String> { cell, _, title in
            var content = UIListContentConfiguration.sidebarHeader()
            content.text = title
            cell.contentConfiguration = content
            cell.accessories = [.outlineDisclosure(options: .init(style: .header))]
        }
        let itemReg = UICollectionView.CellRegistration<UICollectionViewListCell, SidebarItem> { [weak self] cell, _, item in
            var content = UIListContentConfiguration.sidebarCell()
            content.attributedText = item.platformAttributedTitle()
            content.secondaryText = item.subtitle
            if let symbol = item.systemImage {
                content.image = UIImage(systemName: symbol)
            }
            content.textProperties.numberOfLines = 2
            content.secondaryTextProperties.numberOfLines = 2
            cell.contentConfiguration = content
            let marked = self?.isCollapsedSplit == true && item.address == self?.currentShown
            cell.accessories = marked ? [.checkmark()] : []
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { cv, indexPath, row in
            switch row {
            case .panes(let idx):
                return cv.dequeueConfiguredReusableCell(using: paneReg, for: indexPath, item: idx)
            case .header(_, let title):
                return cv.dequeueConfiguredReusableCell(using: headerReg, for: indexPath, item: title)
            case .item(_, let item):
                return cv.dequeueConfiguredReusableCell(using: itemReg, for: indexPath, item: item)
            }
        }
        dataSource.sectionSnapshotHandlers.willCollapseItem = { [weak self] row in
            if case .header(_, let title) = row { self?.closed.insert(title) }
        }
        dataSource.sectionSnapshotHandlers.willExpandItem = { [weak self] row in
            if case .header(_, let title) = row { self?.closed.remove(title) }
        }
    }

    private func reloadSnapshot(blocks: [SidebarBlock]) {
        var snapshot = NSDiffableDataSourceSnapshot<SectionID, RowID>()
        var sectionSnapshots: [(SectionID, NSDiffableDataSourceSectionSnapshot<RowID>)] = []
        for (blockIdx, block) in blocks.enumerated() {
            switch block {
            case .panes:
                let sec = SectionID.panes(blockIdx)
                snapshot.appendSections([sec])
                var sub = NSDiffableDataSourceSectionSnapshot<RowID>()
                sub.append([.panes(blockIdx)])
                sectionSnapshots.append((sec, sub))
            case .sections(let sections):
                for (secIdx, section) in sections.enumerated() {
                    if section.title.isEmpty {
                        let sec = SectionID.top(blockIdx, secIdx)
                        snapshot.appendSections([sec])
                        var sub = NSDiffableDataSourceSectionSnapshot<RowID>()
                        sub.append(section.items.map { .item(sec, $0) })
                        sectionSnapshots.append((sec, sub))
                    } else {
                        let sec = SectionID.drawer(blockIdx, section.title)
                        snapshot.appendSections([sec])
                        var sub = NSDiffableDataSourceSectionSnapshot<RowID>()
                        let header = RowID.header(blockIdx, section.title)
                        sub.append([header])
                        sub.append(section.items.map { .item(sec, $0) }, to: header)
                        if !closed.contains(section.title) { sub.expand([header]) }
                        sectionSnapshots.append((sec, sub))
                    }
                }
            }
        }
        dataSource.apply(snapshot, animatingDifferences: false)
        for (sec, sub) in sectionSnapshots {
            dataSource.apply(sub, to: sec, animatingDifferences: false)
        }
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return false }
        if case .item = row { return true }
        return false
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard case .item(_, let item)? = dataSource.itemIdentifier(for: indexPath) else { return }
        if isCollapsedSplit {
            collectionView.deselectItem(at: indexPath, animated: true)
            pick?(item.address)
        } else if item.address != currentShown {
            pick?(item.address)
        }
    }
}

extension UIKitSidebarController {
    fileprivate func configureNoticeHost() {
        noticeHost.sizingOptions = .intrinsicContentSize
        addChild(noticeHost)
        noticeHost.view.translatesAutoresizingMaskIntoConstraints = false
        noticeHost.view.backgroundColor = .secondarySystemBackground
        view.addSubview(noticeHost.view)
        noticeHost.didMove(toParent: self)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionBottomToEdge = collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        collectionBottomToNotice = collectionView.bottomAnchor.constraint(equalTo: noticeHost.view.topAnchor)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionBottomToEdge,
            noticeHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            noticeHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            noticeHost.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        noticeHost.view.isHidden = true
    }

    fileprivate func syncNotice(session: Session, isCollapsed: Bool) {
        if isCollapsed, let notice = session.notice {
            noticeHost.rootView = AnyView(NoticeBar(notice: notice, retry: session.retry))
            if noticeHost.view.isHidden {
                noticeHost.view.isHidden = false
                collectionBottomToEdge.isActive = false
                collectionBottomToNotice.isActive = true
            }
        } else if !noticeHost.view.isHidden {
            noticeHost.view.isHidden = true
            collectionBottomToNotice.isActive = false
            collectionBottomToEdge.isActive = true
        }
    }

    func syncSelection(shown: String?, isCollapsed: Bool) {
        let oldShown = currentShown
        let wasCollapsed = isCollapsedSplit
        currentShown = shown
        isCollapsedSplit = isCollapsed
        guard dataSource != nil else { return }
        reconfigureCheckmarks(oldShown: oldShown, wasCollapsed: wasCollapsed, newShown: shown, isCollapsed: isCollapsed)
        if isCollapsed {
            for path in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: path, animated: false)
            }
            return
        }
        let targetPath = shown.flatMap { address -> IndexPath? in
            let snap = dataSource.snapshot()
            guard
                let row = snap.itemIdentifiers.first(where: {
                    if case .item(_, let item) = $0 { return item.address == address }
                    return false
                })
            else { return nil }
            return dataSource.indexPath(for: row)
        }
        if let targetPath {
            if collectionView.indexPathsForSelectedItems != [targetPath] {
                collectionView.selectItem(at: targetPath, animated: false, scrollPosition: [])
            }
        } else {
            for path in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: path, animated: false)
            }
        }
    }

    private func reconfigureCheckmarks(
        oldShown: String?,
        wasCollapsed: Bool,
        newShown: String?,
        isCollapsed: Bool
    ) {
        guard oldShown != newShown || wasCollapsed != isCollapsed else { return }
        var snap = dataSource.snapshot()
        let affected = snap.itemIdentifiers.filter { row in
            guard case .item(_, let item) = row else { return false }
            return item.address == oldShown || item.address == newShown
        }
        guard !affected.isEmpty else { return }
        snap.reconfigureItems(affected)
        dataSource.apply(snap, animatingDifferences: false)
    }
}

extension UIKitSidebarController: UISearchResultsUpdating, UISearchBarDelegate {
    func updateSearchResults(for searchController: UISearchController) {
        let trimmed = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != lastSearchedQuery else { return }
        lastSearchedQuery = trimmed
        searchTask?.cancel()
        guard !trimmed.isEmpty else {
            searchResults.render(.idle)
            return
        }
        runSearch(query: trimmed, immediate: false)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        let trimmed = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastSearchedQuery = trimmed
        searchTask?.cancel()
        runSearch(query: trimmed, immediate: true)
    }

    private func runSearch(query: String, immediate: Bool) {
        guard let spec = searchSpec, let ctx else { return }
        searchTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(220))
                if Task.isCancelled { return }
            }
            self?.searchResults.render(.loading)
            do {
                let hits = try await spec.run(query, ctx)
                if Task.isCancelled { return }
                self?.searchResults.render(hits.isEmpty ? .empty(query) : .results(hits))
            } catch {
                if Task.isCancelled { return }
                self?.searchResults.render(.failed(plainly(error)))
            }
        }
    }

    fileprivate func makePaneRoot(index: Int, panes: [JSON], ctx: PaneContext) -> AnyView {
        AnyView(SidebarPanesStack(panes: panes, ctx: ctx) { [weak self] h in self?.paneHeightChanged(index: index, height: h) })
    }

    fileprivate func paneHeightChanged(index: Int, height: CGFloat) {
        guard height > 0, abs((paneHeights[index] ?? 0) - height) > 0.5 else { return }
        paneHeights[index] = height
        guard !pendingInvalidation else { return }
        pendingInvalidation = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingInvalidation = false
            self.collectionView?.collectionViewLayout.invalidateLayout()
            self.collectionView?.layoutIfNeeded()
        }
    }

    fileprivate func updatePaneHosts(blocks: [SidebarBlock], ctx: PaneContext) {
        var keep: Set<Int> = []
        let measureWidth = max(200, collectionView.bounds.width - 32)
        for (idx, block) in blocks.enumerated() {
            guard case .panes(let panes) = block else { continue }
            keep.insert(idx)
            let root = makePaneRoot(index: idx, panes: panes, ctx: ctx)
            if let existing = paneHosts[idx] {
                existing.rootView = root
            } else {
                let host = UIHostingController(rootView: root)
                host.sizingOptions = []
                host.view.backgroundColor = .clear
                paneHeights[idx] = max(44, ceil(host.sizeThatFits(in: CGSize(width: measureWidth, height: 10_000)).height))
                paneHosts[idx] = host
            }
        }
        for stale in Set(paneHosts.keys).subtracting(keep) {
            paneHeights.removeValue(forKey: stale)
            if let host = paneHosts.removeValue(forKey: stale), host.parent != nil {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
        }
    }

    fileprivate func refreshPaneHosts(blocks: [SidebarBlock], ctx: PaneContext) {
        for (idx, block) in blocks.enumerated() {
            if case .panes(let panes) = block, let host = paneHosts[idx] {
                host.rootView = makePaneRoot(index: idx, panes: panes, ctx: ctx)
            }
        }
    }
}

@MainActor
private final class HostedPaneCell: UICollectionViewCell {
    private weak var attachedHost: UIHostingController<AnyView>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        contentView.clipsToBounds = true
        backgroundColor = .clear
        contentView.backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func attach(_ host: UIHostingController<AnyView>, to parent: UIViewController) {
        guard attachedHost !== host || host.view.superview !== contentView else { return }
        if let old = attachedHost, old !== host, old.view.superview === contentView {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        if host.parent !== parent {
            if host.parent != nil {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
            parent.addChild(host)
            host.didMove(toParent: parent)
        }
        host.view.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: contentView.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        attachedHost = host
    }
}
#endif

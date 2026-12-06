#if os(iOS)
import MoldableCore
import UIKit

// Search results overlay for `UISearchController` in the iOS/iPadOS sidebar: a native
// `.sidebar` list with `UIContentUnavailableConfiguration` for loading, no-results, and
// offline states, leaving the underlying catalog completely untouched while searching.

@MainActor
final class UIKitSearchResultsController: UIViewController, UICollectionViewDelegate {
    enum State: Equatable {
        case idle
        case loading
        case results([SidebarSearchHit])
        case empty(String)
        case failed(String)
    }

    var onPick: (@MainActor (String) -> Void)?
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, SidebarSearchHit>!

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let config = UICollectionLayoutListConfiguration(appearance: .sidebar)
        let layout = UICollectionViewCompositionalLayout.list(using: config)
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        view.addSubview(collectionView)

        let reg = UICollectionView.CellRegistration<UICollectionViewListCell, SidebarSearchHit> { cell, _, hit in
            var content = UIListContentConfiguration.sidebarCell()
            content.text = hit.title
            content.secondaryText = hit.subtitle
            content.image = UIImage(systemName: "doc.text")
            content.textProperties.numberOfLines = 2
            content.secondaryTextProperties.numberOfLines = 1
            cell.contentConfiguration = content
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { cv, path, hit in
            cv.dequeueConfiguredReusableCell(using: reg, for: path, item: hit)
        }
    }

    func render(_ state: State) {
        loadViewIfNeeded()
        var snap = NSDiffableDataSourceSnapshot<Int, SidebarSearchHit>()
        snap.appendSections([0])
        switch state {
        case .idle:
            contentUnavailableConfiguration = nil
        case .loading:
            contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
        case .results(let hits):
            contentUnavailableConfiguration = nil
            snap.appendItems(hits, toSection: 0)
        case .empty(let query):
            var empty = UIContentUnavailableConfiguration.search()
            empty.text = "No Results for “\(query)”"
            contentUnavailableConfiguration = empty
        case .failed(let message):
            var problem = UIContentUnavailableConfiguration.empty()
            problem.image = UIImage(systemName: "exclamationmark.triangle")
            problem.text = "Cannot Search"
            problem.secondaryText = message
            contentUnavailableConfiguration = problem
        }
        dataSource.apply(snap, animatingDifferences: false)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let hit = dataSource.itemIdentifier(for: indexPath) else { return }
        onPick?(hit.address)
    }
}
#endif

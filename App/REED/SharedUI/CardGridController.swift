import CardSurface
import CorePrimitives
import REEDCore
import REEDDesignSystem
import SwiftUI
import UIKit

final class CardGridViewController: UIViewController, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private static let headerKind = UICollectionView.elementKindSectionHeader
    private static let hostingCellID = "HostingCell"
    private static let topSectionID = "__top__"
    private static let bottomSectionID = "__bottom__"

    private enum DisplayItem: Hashable {
        case card(String)
        case top
        case bottom
    }

    var library: LibraryModel?
    var onSelect: ((GridCard) -> Void)?
    var onContextMenu: ((GridCard) -> UIMenu?)?
    var onRefresh: (@MainActor () async -> Void)? {
        didSet {
            updateRefreshControl()
        }
    }
    var configureHeaderAccessory: ((String, UIViewController?) -> UIViewController?)?
    var makeTopConfig: (() -> UIContentConfiguration)?
    var makeBottomConfig: (() -> UIContentConfiguration)?
    var layoutPolicy: GridLayoutPolicy = .standard
    var prefetchPolicy: GridPrefetchPolicy = .standard {
        didSet {
            if prefetchPolicy != oldValue {
                prefetchDriver.cancel()
                prefetchDriver = GridPrefetchDriver(policy: prefetchPolicy)
            }
        }
    }
    var verticalPadding: CGFloat = 0
    var usesCanvasBackground = true {
        didSet {
            if isViewLoaded {
                let backgroundColor: UIColor = usesCanvasBackground ? UIColor(REEDColor.canvas) : .clear
                view.backgroundColor = backgroundColor
                collectionView.backgroundColor = backgroundColor
            }
        }
    }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<String, DisplayItem>!
    private var sectionModels: [String: GridSectionModel] = [:]
    private var cardsByID: [String: GridCard] = [:]
    private var lastAppliedSections: [GridSectionModel] = []
    private var lastHasTop = false
    private var lastHasBottom = false
    private var prefetchDriver = GridPrefetchDriver<URL>(policy: .standard)
    private let refreshRunner = CardGridRefreshRunner()

    override func viewDidLoad() {
        super.viewDidLoad()
        let backgroundColor: UIColor = usesCanvasBackground ? UIColor(REEDColor.canvas) : .clear
        view.backgroundColor = backgroundColor

        let layout = makeLayout()
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = backgroundColor
        collectionView.alwaysBounceVertical = true
        collectionView.topEdgeEffect.style = .soft
        collectionView.bottomEdgeEffect.style = .soft
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.register(CardCollectionCell.self, forCellWithReuseIdentifier: CardCollectionCell.reuseIdentifier)
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: Self.hostingCellID)
        collectionView.register(
            CardGridHeaderView.self,
            forSupplementaryViewOfKind: Self.headerKind,
            withReuseIdentifier: CardGridHeaderView.reuseIdentifier
        )

        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        dataSource = UICollectionViewDiffableDataSource<String, DisplayItem>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, item in
            guard let self else {
                return UICollectionViewCell()
            }
            switch item {
            case let .card(cardID):
                guard let cell = collectionView.dequeueReusableCell(
                    withReuseIdentifier: CardCollectionCell.reuseIdentifier,
                    for: indexPath
                ) as? CardCollectionCell,
                      let card = self.cardsByID[cardID],
                      let library = self.library else {
                    return UICollectionViewCell()
                }
                let scale = collectionView.traitCollection.displayScale
                cell.configure(card: card, library: library, displayScale: scale > 0 ? scale : 2)
                return cell
            case .top:
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.hostingCellID, for: indexPath)
                if let makeTopConfig = self.makeTopConfig {
                    cell.contentConfiguration = makeTopConfig()
                }
                return cell
            case .bottom:
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.hostingCellID, for: indexPath)
                if let makeBottomConfig = self.makeBottomConfig {
                    cell.contentConfiguration = makeBottomConfig()
                }
                return cell
            }
        }

        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            guard let self,
                  kind == Self.headerKind,
                  let header = collectionView.dequeueReusableSupplementaryView(
                    ofKind: kind,
                    withReuseIdentifier: CardGridHeaderView.reuseIdentifier,
                    for: indexPath
                  ) as? CardGridHeaderView,
                  let sectionID = self.dataSource.sectionIdentifier(for: indexPath.section),
                  let model = self.sectionModels[sectionID],
                  let title = model.title else {
                return UICollectionReusableView()
            }
            header.configure(title: title, sectionID: sectionID, configureAccessory: self.configureHeaderAccessory)
            return header
        }

        updateRefreshControl()
        applySnapshotNow()
    }

    func apply(sections: [GridSectionModel]) {
        let hasTop = makeTopConfig != nil
        let hasBottom = makeBottomConfig != nil
        let structuralChange = sections != lastAppliedSections || hasTop != lastHasTop || hasBottom != lastHasBottom
        lastAppliedSections = sections
        lastHasTop = hasTop
        lastHasBottom = hasBottom

        let previousCards = cardsByID
        var nextSections: [String: GridSectionModel] = [:]
        var nextCards: [String: GridCard] = [:]
        var changedCardIDs: [DisplayItem] = []
        for section in sections {
            nextSections[section.id] = section
            for card in section.cards {
                nextCards[card.id] = card
                if let previous = previousCards[card.id], previous != card {
                    changedCardIDs.append(.card(card.id))
                }
            }
        }
        sectionModels = nextSections
        cardsByID = nextCards

        if isViewLoaded && structuralChange {
            applySnapshotNow(reconfiguring: changedCardIDs)
        }
    }

    private func applySnapshotNow(reconfiguring changedItems: [DisplayItem] = []) {
        guard dataSource != nil else {
            return
        }
        var snapshot = NSDiffableDataSourceSnapshot<String, DisplayItem>()
        if lastHasTop {
            snapshot.appendSections([Self.topSectionID])
            snapshot.appendItems([.top], toSection: Self.topSectionID)
        }
        for section in lastAppliedSections where !section.cards.isEmpty {
            snapshot.appendSections([section.id])
            snapshot.appendItems(section.cards.map { .card($0.id) }, toSection: section.id)
        }
        if lastHasBottom {
            snapshot.appendSections([Self.bottomSectionID])
            snapshot.appendItems([.bottom], toSection: Self.bottomSectionID)
        }
        let existingIDs = Set(snapshot.itemIdentifiers)
        let validReconfigure = changedItems.filter { existingIDs.contains($0) }
        if !validReconfigure.isEmpty {
            snapshot.reconfigureItems(validReconfigure)
        }
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
            guard let self,
                  let sectionID = self.dataSource.sectionIdentifier(for: sectionIndex) else {
                return nil
            }
            let containerWidth = environment.container.effectiveContentSize.width
            let geometry = self.layoutPolicy.geometry(forContainerWidth: containerWidth)
            let leading = geometry.leadingInset
            let trailing = geometry.trailingInset

            if sectionID == Self.topSectionID || sectionID == Self.bottomSectionID {
                let itemSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1),
                    heightDimension: .estimated(120)
                )
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                let section = NSCollectionLayoutSection(group: group)
                let topInset = sectionIndex == 0 ? self.verticalPadding : REEDSpacing.section
                let bottomInset = sectionID == Self.bottomSectionID ? REEDSpacing.section : 0
                section.contentInsets = NSDirectionalEdgeInsets(
                    top: topInset,
                    leading: leading,
                    bottom: bottomInset,
                    trailing: trailing
                )
                return section
            }

            let spacing = geometry.spacing
            let columns = geometry.columns
            let cardWidth = geometry.cardWidth
            let cardHeight = geometry.cardHeight
            let itemSize = NSCollectionLayoutSize(
                widthDimension: .absolute(cardWidth),
                heightDimension: .absolute(cardHeight)
            )
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let groupSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1),
                heightDimension: .absolute(cardHeight)
            )
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: groupSize,
                repeatingSubitem: item,
                count: columns
            )
            group.interItemSpacing = .fixed(spacing)

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = spacing
            let hasHeader = self.sectionModels[sectionID]?.title != nil
            let isFirst = sectionIndex == 0
            let isLast = sectionIndex == self.dataSource.snapshot().numberOfSections - 1
            section.contentInsets = NSDirectionalEdgeInsets(
                top: isFirst && !hasHeader ? self.verticalPadding : (hasHeader ? REEDSpacing.gap : 0),
                leading: leading,
                bottom: isLast ? REEDSpacing.section : REEDSpacing.section,
                trailing: trailing
            )

            if hasHeader {
                let headerSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1),
                    heightDimension: .estimated(44)
                )
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: headerSize,
                    elementKind: Self.headerKind,
                    alignment: .top
                )
                section.boundarySupplementaryItems = [header]
            }

            return section
        }
    }

    private func updateRefreshControl() {
        guard isViewLoaded else {
            return
        }
        if onRefresh != nil {
            if collectionView.refreshControl == nil {
                let refresh = UIRefreshControl()
                refresh.addTarget(self, action: #selector(handleRefresh(_:)), for: .valueChanged)
                collectionView.refreshControl = refresh
            }
        } else {
            collectionView.refreshControl = nil
        }
    }

    @objc private func handleRefresh(_ control: UIRefreshControl) {
        guard let onRefresh else {
            control.endRefreshing()
            return
        }
        refreshRunner.begin(action: onRefresh) { [weak control] in
            control?.endRefreshing()
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard case let .card(cardID) = dataSource.itemIdentifier(for: indexPath),
              let card = cardsByID[cardID] else {
            return
        }
        onSelect?(card)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard case let .card(cardID) = dataSource.itemIdentifier(for: indexPath),
              let card = cardsByID[cardID],
              let menu = onContextMenu?(card) else {
            return nil
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            menu
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard let library else {
            return
        }
        let orderedCards = lastAppliedSections.flatMap(\.cards)
        guard !orderedCards.isEmpty else {
            return
        }
        let indexByID = Dictionary(
            orderedCards.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        let requestedIndices = indexPaths.compactMap { indexPath -> Int? in
            guard case let .card(cardID) = dataSource.itemIdentifier(for: indexPath) else {
                return nil
            }
            return indexByID[cardID]
        }
        let plannedIndices = GridPrefetchPlanner.plan(
            requested: requestedIndices,
            totalCount: orderedCards.count,
            policy: prefetchPolicy
        )
        let urls = plannedIndices.compactMap { index -> URL? in
            guard let cover = orderedCards[index].cover else {
                return nil
            }
            switch cover {
            case let .articleFile(materialID, _), let .stored(materialID):
                return library.coverFile(materialID)
            case .remote:
                return nil
            }
        }
        let scale = collectionView.traitCollection.displayScale > 0 ? collectionView.traitCollection.displayScale : 2
        prefetchDriver.schedule(items: urls) { batch in
            await ImageFiles.preloadCovers(urls: batch, displayScale: scale)
        }
    }
}

private final class CardGridHeaderView: UICollectionReusableView {
    static let reuseIdentifier = "CardGridHeaderView"

    private let titleLabel = UILabel()
    private var titleTrailingConstraint: NSLayoutConstraint?
    private var accessoryHost: UIViewController?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let baseFont = UIFont.preferredFont(forTextStyle: .title1)
        let descriptor = baseFont.fontDescriptor.withSymbolicTraits(.traitBold) ?? baseFont.fontDescriptor
        titleLabel.font = UIFont(descriptor: descriptor, size: baseFont.pointSize)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)
        let trailing = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
        titleTrailingConstraint = trailing
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            trailing,
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: REEDSpacing.sm),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func configure(
        title: String,
        sectionID: String,
        configureAccessory: ((String, UIViewController?) -> UIViewController?)?
    ) {
        titleLabel.text = title
        if let nextHost = configureAccessory?(sectionID, accessoryHost) {
            titleTrailingConstraint?.isActive = false
            if nextHost !== accessoryHost {
                accessoryHost?.view.removeFromSuperview()
                nextHost.view.backgroundColor = .clear
                nextHost.view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(nextHost.view)
                NSLayoutConstraint.activate([
                    nextHost.view.trailingAnchor.constraint(equalTo: trailingAnchor),
                    nextHost.view.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
                    nextHost.view.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: REEDSpacing.xs),
                ])
                accessoryHost = nextHost
            }
        } else {
            if let existing = accessoryHost {
                existing.view.removeFromSuperview()
                accessoryHost = nil
            }
            titleTrailingConstraint?.isActive = true
        }
    }
}

@MainActor
final class CardGridRefreshRunner {
    private let refreshTask = LatestTask()

    func begin(
        action: @escaping @MainActor () async -> Void,
        finish: @escaping @MainActor () -> Void
    ) {
        refreshTask.replace {
            await action()
            finish()
        }
    }
}

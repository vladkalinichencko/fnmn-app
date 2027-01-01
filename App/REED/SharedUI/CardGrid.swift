import REEDCore
import REEDDesignSystem
import SwiftUI
import UIKit

enum GridSectionContent: Hashable {
    case cards([GridCard])
    case custom(id: String)
}

struct GridSectionModel: Hashable, Identifiable {
    let id: String
    let title: String?
    let cards: [GridCard]
}

struct CardGrid<TopContent: View, BottomContent: View, HeaderAccessory: View>: UIViewControllerRepresentable {
    let sections: [GridSectionModel]
    let library: LibraryModel
    var onSelect: (GridCard) -> Void
    var onContextMenu: ((GridCard) -> UIMenu?)?
    var onRefresh: (() async -> Void)?
    var headerAccessory: ((String) -> HeaderAccessory?)?
    var topContent: TopContent?
    var bottomContent: BottomContent?
    var verticalPadding: CGFloat = 0
    var usesCanvasBackground = true

    func makeUIViewController(context: Context) -> CardGridViewController {
        let controller = CardGridViewController()
        configure(controller)
        return controller
    }

    func updateUIViewController(_ controller: CardGridViewController, context: Context) {
        configure(controller)
    }

    private func configure(_ controller: CardGridViewController) {
        controller.library = library
        controller.onSelect = onSelect
        controller.onContextMenu = onContextMenu
        controller.onRefresh = onRefresh
        if let headerAccessory {
            controller.configureHeaderAccessory = { sectionID, existing in
                guard let view = headerAccessory(sectionID) else {
                    return nil
                }
                if let host = existing as? UIHostingController<HeaderAccessory> {
                    host.rootView = view
                    return host
                }
                return UIHostingController(rootView: view)
            }
        } else {
            controller.configureHeaderAccessory = nil
        }
        if let topContent {
            controller.makeTopConfig = {
                UIHostingConfiguration {
                    topContent
                }
                .margins(.all, 0)
                .background(.clear)
            }
        } else {
            controller.makeTopConfig = nil
        }
        if let bottomContent {
            controller.makeBottomConfig = {
                UIHostingConfiguration {
                    bottomContent
                }
                .margins(.all, 0)
                .background(.clear)
            }
        } else {
            controller.makeBottomConfig = nil
        }
        controller.verticalPadding = verticalPadding
        controller.usesCanvasBackground = usesCanvasBackground
        controller.apply(sections: sections)
    }
}

extension CardGrid where TopContent == EmptyView, BottomContent == EmptyView, HeaderAccessory == EmptyView {
    init(
        sections: [GridSectionModel],
        library: LibraryModel,
        onSelect: @escaping (GridCard) -> Void,
        onContextMenu: ((GridCard) -> UIMenu?)? = nil,
        onRefresh: (() async -> Void)? = nil,
        verticalPadding: CGFloat = 0,
        usesCanvasBackground: Bool = true
    ) {
        self.sections = sections
        self.library = library
        self.onSelect = onSelect
        self.onContextMenu = onContextMenu
        self.onRefresh = onRefresh
        self.headerAccessory = nil
        self.topContent = nil
        self.bottomContent = nil
        self.verticalPadding = verticalPadding
        self.usesCanvasBackground = usesCanvasBackground
    }
}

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
    var onRefresh: (() async -> Void)? {
        didSet {
            updateRefreshControl()
        }
    }
    var configureHeaderAccessory: ((String, UIViewController?) -> UIViewController?)?
    var makeTopConfig: (() -> UIContentConfiguration)?
    var makeBottomConfig: (() -> UIContentConfiguration)?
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
    private var prefetchTask: Task<Void, Never>?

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
            let leading = REEDPageWidth.grid.leadingInset(for: containerWidth)
            let trailing = REEDPageWidth.grid.trailingInset(for: containerWidth)
            let innerWidth = max(containerWidth - leading - trailing, 1)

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

            let spacing = REEDSpacing.gap
            let columns = REEDCardColumns<GridCard, EmptyView>.columns(
                forWidth: innerWidth,
                idealWidth: REEDMetrics.cardIdealWidth,
                spacing: spacing
            )
            let cardWidth = REEDCardColumns<GridCard, EmptyView>.itemWidth(
                forWidth: innerWidth,
                idealWidth: REEDMetrics.cardIdealWidth,
                spacing: spacing
            )
            let cardHeight = cardWidth / REEDMetrics.cardAspect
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
        Task { @MainActor in
            await onRefresh()
            control.endRefreshing()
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
        let urls = indexPaths.compactMap { indexPath -> URL? in
            guard case let .card(cardID) = dataSource.itemIdentifier(for: indexPath),
                  let cover = cardsByID[cardID]?.cover else {
                return nil
            }
            switch cover {
            case let .articleFile(materialID, _), let .stored(materialID):
                return library.coverFile(materialID)
            case .remote:
                return nil
            }
        }
        guard !urls.isEmpty else {
            return
        }
        let scale = collectionView.traitCollection.displayScale > 0 ? collectionView.traitCollection.displayScale : 2
        prefetchTask?.cancel()
        prefetchTask = Task(priority: .utility) {
            await ImageFiles.preloadCovers(urls: urls, displayScale: scale)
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
enum CardContextMenus {
    static func menu(
        for card: GridCard,
        library: LibraryModel,
        imports: ImportJobs,
        dialogs: LibraryDialogs,
        selection: ItemSelection?
    ) -> UIMenu? {
        switch card.kind {
        case let .item(item, album, _, _, _, _, _):
            return itemMenu(
                item: item,
                album: album,
                library: library,
                imports: imports,
                dialogs: dialogs,
                selection: selection
            )
        case let .collection(album, _):
            guard album.grouping == .albums else {
                return nil
            }
            return collectionMenu(album: album, dialogs: dialogs)
        }
    }

    private static func itemMenu(
        item: LibraryItem,
        album: String?,
        library: LibraryModel,
        imports: ImportJobs,
        dialogs: LibraryDialogs,
        selection: ItemSelection?
    ) -> UIMenu {
        var children: [UIMenuElement] = []
        if let selection {
            let isSelected = selection.contains(item.id)
            children.append(
                UIAction(
                    title: isSelected ? "Deselect" : "Select Multiple",
                    image: UIImage(systemName: isSelected ? "circle" : "checkmark.circle")
                ) { _ in
                    selection.toggleFromMenu(item.id)
                }
            )
        }
        children.append(
            UIAction(
                title: "Add to Collection…",
                image: UIImage(systemName: "rectangle.stack.badge.plus")
            ) { _ in
                dialogs.send(.pickAlbum(itemIDs: [item.id]))
            }
        )
        if let album, library.snapshot.albums(of: item.id).contains(album) {
            children.append(
                UIAction(
                    title: "Remove from Collection",
                    image: UIImage(systemName: "rectangle.stack.badge.minus")
                ) { _ in
                    Task {
                        await library.apply(.removeFromCollection(album, itemID: item.id))
                    }
                }
            )
        }
        let status = library.progress.status(of: item.id)
        let shouldMarkRead = !status.isRead
        children.append(
            UIAction(
                title: shouldMarkRead ? "Mark Read" : "Mark Unread",
                image: UIImage(systemName: shouldMarkRead ? "checkmark.circle" : "circle")
            ) { _ in
                library.apply(.setRead(shouldMarkRead, itemID: item.id))
            }
        )
        if item.kind != .link && item.kind != .hub && status.isStarted {
            children.append(
                UIAction(
                    title: "Remove from Continue",
                    image: UIImage(systemName: "arrow.counterclockwise")
                ) { _ in
                    library.apply(.reset(itemID: item.id))
                }
            )
        }
        children.append(
            UIAction(
                title: "Rename",
                image: UIImage(systemName: "pencil")
            ) { _ in
                dialogs.sendAfterMenu(.renameMaterial(itemID: item.id, title: item.title))
            }
        )
        if let originalURL = library.original(of: item.id, page: item.originalURL) {
            switch originalURL {
            case let .web(webURL):
                children.append(
                    UIAction(
                        title: "Open Original",
                        image: UIImage(systemName: "safari")
                    ) { _ in
                        UIApplication.shared.open(webURL)
                    }
                )
            case let .file(fileURL):
                children.append(
                    UIAction(
                        title: "Open Original",
                        image: UIImage(systemName: "doc")
                    ) { _ in
                        Task {
                            await library.preview(fileURL)
                        }
                    }
                )
            }
        }
        children.append(
            UIAction(
                title: "Delete",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                dialogs.sendAfterMenu(.confirmDelete(itemIDs: [item.id]))
            }
        )
        return UIMenu(children: children)
    }

    private static func collectionMenu(album: AlbumSummary, dialogs: LibraryDialogs) -> UIMenu {
        let rename = UIAction(
            title: "Rename",
            image: UIImage(systemName: "pencil")
        ) { _ in
            dialogs.send(.renameAlbum(album.name))
        }
        let delete = UIAction(
            title: "Delete Collection",
            image: UIImage(systemName: "trash"),
            attributes: .destructive
        ) { _ in
            dialogs.sendAfterMenu(.confirmAlbumDelete(album.name))
        }
        return UIMenu(children: [rename, delete])
    }
}

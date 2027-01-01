import CardSurface
import REEDCore
import SwiftUI
import REEDDesignSystem

struct AlbumTile: View {
    let album: AlbumSummary
    var membership: CollectionMembership?
    @Environment(WindowNavigation.self) private var navigation

    var body: some View {
        Button(action: open) {
            label
        }
        .buttonStyle(.plain)
        .modifier(AlbumTileBehavior(album: album))
        .modifier(AlbumZoomSource(route: route))
    }

    private var route: Route {
        album.route
    }

    private func open() {
        navigation.open(route)
    }

    private var label: some View {
        AlbumFan(front: album.front)
            .overlay {
                REEDCollectionCaption(title: album.name, count: album.count)
            }
            .overlay(alignment: .topTrailing) {
                if let membership {
                    CollectionMembershipBadge(state: membership, showsBacking: true)
                }
            }
            .contentShape(.rect)
    }
}

private struct CollectionMembershipBadge: View {
    let state: CollectionMembership
    var showsBacking = false

    var body: some View {
        switch state {
        case .all:
            REEDCornerBadge(
                systemImage: "checkmark.circle.fill",
                foregroundStyle: REEDColor.accent,
                showsBacking: showsBacking
            )
        case .partial:
            REEDCornerBadge(
                systemImage: "minus.circle.fill",
                foregroundStyle: REEDColor.accent,
                showsBacking: showsBacking
            )
        case .none:
            EmptyView()
        }
    }
}

extension AlbumSummary {
    var route: Route {
        switch grouping {
        case .albums:
            .album(name)
        case .authors, .types, .months:
            .group(grouping, key)
        }
    }
}

struct AlbumList: View {
    let albums: [AlbumSummary]
    var pickerItemIDs: [String]?

    var body: some View {
        CardList(items: albums) { album in
            AlbumRow(
                album: album,
                pickerItemIDs: pickerItemIDs
            )
        }
    }
}

private struct AlbumRow: View {
    let album: AlbumSummary
    var pickerItemIDs: [String]?
    @Environment(LibraryModel.self) private var library
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(WindowNavigation.self) private var navigation

    private var membership: CollectionMembership? {
        guard let pickerItemIDs else {
            return nil
        }
        return CollectionMembership.state(
            of: pickerItemIDs,
            in: album.name
        ) { itemID in
            library.snapshot.albums(of: itemID)
        }
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                AlbumRowStack(front: album.front)
                VStack(alignment: .leading, spacing: 3) {
                    Text(album.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("^[\(album.count) item](inflect: true)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(REEDColor.metaText)
                }
                Spacer(minLength: 4)
                if let membership {
                    CollectionMembershipBadge(state: membership)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .modifier(AlbumTileBehavior(album: album))
        .modifier(AlbumZoomSource(route: pickerItemIDs == nil ? album.route : nil))
    }

    private func open() {
        guard let pickerItemIDs else {
            navigation.open(album.route)
            return
        }
        let currentState = membership ?? .none
        dialogs.send(.dismiss)
        if currentState == .all {
            library.send(.applyBatch(pickerItemIDs.map { .removeFromCollection(album.name, itemID: $0) }))
        } else {
            library.send(.apply(.addToCollection(album.name, itemIDs: pickerItemIDs)))
        }
    }
}

private struct AlbumFan: View {
    let front: [LibraryItem]

    var body: some View {
        REEDCollectionStack(showsBackingSheets: !front.isEmpty) {
            if let firstItem = front.first {
                if let itemCover = firstItem.cover {
                    CoverImage(cover: itemCover, cornerRadius: REEDRadius.tile, showsVignette: true) {
                        titleFace(firstItem)
                    }
                } else {
                    titleFace(firstItem)
                }
            } else {
                Image(systemName: "rectangle.stack")
                    .font(.largeTitle)
                    .foregroundStyle(REEDColor.metaText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func titleFace(_ item: LibraryItem) -> some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            itemTitle(item.title)
                .font(.headline.weight(.black))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
            if let excerpt = item.excerpt, !excerpt.isEmpty {
                Text(excerpt)
                    .font(.callout)
                    .foregroundStyle(REEDColor.metaText)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(REEDMetrics.cardPadding)
        .padding(.top, REEDSpacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct AlbumRowStack: View {
    let front: [LibraryItem]

    private static let cardWidth: CGFloat = ListThumbMetrics.width
    private static let cardHeight: CGFloat = ListThumbMetrics.height
    private static let cornerRadius: CGFloat = ListThumbMetrics.cornerRadius

    var body: some View {
        ZStack(alignment: .leading) {
            if let firstItem = front.first {
                blankCard(depth: 2)
                    .rotationEffect(.degrees(5))
                    .offset(x: 20, y: -1)
                blankCard(depth: 1)
                    .rotationEffect(.degrees(-3))
                    .offset(x: 12, y: 1)
                rowCard(firstItem)
                    .offset(x: 4)
            } else {
                blankCard(depth: 0)
                    .overlay {
                        Image(systemName: "rectangle.stack")
                            .font(.callout)
                            .foregroundStyle(REEDColor.metaText)
                    }
                    .rotationEffect(.degrees(-4))
                    .offset(x: 4)
            }
        }
        .frame(width: 64, height: Self.cardHeight + 6, alignment: .leading)
    }

    private func blankCard(depth: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return shape
            .fill(REEDColor.stackCardTint(depth: depth))
            .overlay {
                shape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .frame(width: Self.cardWidth, height: Self.cardHeight)
    }

    private func rowCard(_ item: LibraryItem) -> some View {
        REEDCardThumbnail(width: ListThumbMetrics.width) {
            if let itemCover = item.cover {
                CoverImage(
                    cover: itemCover,
                    cornerRadius: 0,
                    size: ListThumbMetrics.size,
                    showsVignette: false
                ) {
                    frontTitleFace(item)
                }
            } else {
                frontTitleFace(item)
            }
        }
    }

    private func frontTitleFace(_ item: LibraryItem) -> some View {
        Text(item.title)
            .font(.system(size: 6, weight: .black))
            .foregroundStyle(.primary)
            .lineLimit(5)
            .multilineTextAlignment(.leading)
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(REEDColor.stackCardTint(depth: 0))
    }
}

private struct AlbumZoomSource: ViewModifier {
    let route: Route?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let route {
            content.zoomSource(of: route)
        } else {
            content
        }
    }
}

private struct AlbumTileBehavior: ViewModifier {
    let album: AlbumSummary
    @Environment(LibraryModel.self) private var library
    @Environment(LibraryDialogs.self) private var dialogs

    @ViewBuilder
    func body(content: Content) -> some View {
        if album.grouping == .albums {
            content
                .dropDestination(for: String.self) { droppedItemIDs, _ in
                    library.send(.apply(.addToCollection(album.name, itemIDs: droppedItemIDs)))
                    return !droppedItemIDs.isEmpty
                }
                .sensoryFeedback(.success, trigger: album.count) { previousCount, updatedCount in
                    updatedCount > previousCount
                }
                .contextMenu {
                    Button("Rename", systemImage: "pencil") {
                        dialogs.send(.renameAlbum(album.name))
                    }
                    Button("Delete Collection", systemImage: "trash", role: .destructive) {
                        dialogs.sendAfterMenu(.confirmAlbumDelete(album.name))
                    }
                    .tint(REEDColor.destructive)
                }
        } else {
            content
        }
    }
}

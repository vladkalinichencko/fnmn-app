import CardSurface
import REEDCore
import REEDDesignSystem
import SwiftUI
import UIKit

struct ItemGrid: View {
    let items: [LibraryItem]
    var album: String?
    var query = ""
    var dimmed = false
    var showsEmptyProgress = false

    var body: some View {
        REEDCardColumns(items: items, idealWidth: REEDMetrics.cardIdealWidth) { item in
            ItemTile(
                item: item,
                album: album,
                query: query,
                dimmed: dimmed,
                showsEmptyProgress: showsEmptyProgress
            )
        }
    }
}

struct ItemTile: View {
    let item: LibraryItem
    var album: String?
    var query = ""
    var dimmed = false
    var showsEmptyProgress = false
    var collectionLabel: String?
    var matchedExcerpt: String?
    var matchedSpans: [TextSpan] = []
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.openURL) private var openURL
    @Environment(\.itemSelection) private var selection

    private var progress: Double? {
        library.progress.readings[item.id]?.progress
    }

    private var job: ImportJob? {
        imports.job(of: item.id)
    }

    var body: some View {
        let activeImportJob = job

        Button(action: tap) {
            unifiedTile(job: activeImportJob)
                .overlay(alignment: .topTrailing) {
                    SelectionMark(itemID: item.id)
                }
        }
        .buttonStyle(.plain)
        .zoomSource(of: item.id)
        .draggable(item.id)
        .contextMenu {
            ItemActions(items: [item], album: album)
        }
    }

    private func unifiedTile(job: ImportJob?) -> some View {
        let displayedProgress = job?.fraction ?? progress

        return REEDTile(progress: displayedProgress, showsEmptyProgress: showsEmptyProgress) {
            if let itemCover = item.cover {
                CoverImage(cover: itemCover, cornerRadius: 0) {
                    excerptBackdrop
                }
                .saturation(dimmed ? 0.4 : 1)
                .opacity(dimmed ? 0.78 : 1)
            } else {
                excerptBackdrop
                    .opacity(dimmed ? 0.78 : 1)
            }
        } caption: {
            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                header(job)
                title.lineLimit(3)
                if let collectionLabel, !collectionLabel.isEmpty {
                    Label(collectionLabel, systemImage: "rectangle.stack")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(REEDColor.metaText)
                        .lineLimit(1)
                }
                if let activeImportJob = job {
                    JobStatus(phase: activeImportJob.phase)
                }
            }
        }
    }

    private var excerptBackdrop: some View {
        ZStack(alignment: .topLeading) {
            REEDColor.plateTint
            if let matchedExcerpt, !matchedExcerpt.isEmpty {
                Text(AttributedString.highlighted(matchedExcerpt, spans: matchedSpans))
                    .font(.callout)
                    .foregroundStyle(REEDColor.metaText)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .padding(REEDMetrics.cardPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let itemExcerpt = item.excerpt, !itemExcerpt.isEmpty {
                itemText(itemExcerpt, matching: query)
                    .font(.callout)
                    .foregroundStyle(REEDColor.metaText)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .padding(REEDMetrics.cardPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let sourceName = item.source?.name {
                Text(sourceName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(REEDColor.metaText)
                    .padding(REEDMetrics.cardPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private var title: some View {
        itemTitle(item.title, matching: query)
            .font(.title3.weight(.black))
            .foregroundStyle(dimmed ? REEDColor.metaText : .primary)
            .lineLimit(4)
            .multilineTextAlignment(.leading)
    }

    private func header(_ job: ImportJob?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            if let materialSource = item.source {
                Text(materialSource.name)
                    .lineLimit(1)
            } else if let addedDate = item.addedAt {
                Text(addedDate.formatted(date: .numeric, time: .omitted))
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(REEDColor.metaText)
    }

    private func open() {
        ItemOpener(library: library, imports: imports, navigation: navigation, openURL: openURL).open(item)
    }

    private func tap() {
        if let selection, selection.isSelecting {
            selection.toggle(item.id)
        } else {
            open()
        }
    }
}

struct TileCard<Content: View>: View {
    let progress: Double?
    let color: Color
    let content: Content

    init(progress: Double? = nil, color: Color = REEDColor.accent, @ViewBuilder content: () -> Content) {
        self.progress = progress
        self.color = color
        self.content = content()
    }

    var body: some View {
        REEDTileCard(progress: progress, progressColor: color, aspectRatio: REEDMetrics.cardAspect) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

struct CoverImage<Fallback: View>: View {
    let cover: Cover
    var cornerRadius: CGFloat
    var side: CGFloat?
    var size: CGSize?
    var showsVignette = true
    private let fallback: Fallback
    @Environment(LibraryModel.self) private var library

    init(
        cover: Cover,
        cornerRadius: CGFloat = REEDRadius.concentric(REEDRadius.tile, inset: REEDMetrics.cardPadding),
        side: CGFloat? = nil,
        size: CGSize? = nil,
        showsVignette: Bool = true,
        @ViewBuilder fallback: () -> Fallback
    ) {
        self.cover = cover
        self.cornerRadius = cornerRadius
        self.side = side
        self.size = size
        self.showsVignette = showsVignette
        self.fallback = fallback()
    }

    var body: some View {
        if let size {
            picture.frame(width: size.width, height: size.height)
        } else if let side {
            picture.frame(width: side, height: side)
        } else {
            picture.frame(maxWidth: .infinity, minHeight: 80, maxHeight: .infinity)
        }
    }

    private var coverURL: URL {
        switch cover {
        case let .articleFile(materialID, _), let .stored(materialID):
            library.coverFile(materialID)
        case let .remote(remoteURL):
            remoteURL
        }
    }

    private var targetPointSize: CGSize {
        if let size {
            return size
        }
        if let side {
            return CGSize(width: side, height: side)
        }
        return REEDCollectionStack<EmptyView>.cardSize(forWidth: REEDMetrics.cardIdealWidth)
    }

    private var picture: some View {
        let clipShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let vignetteRadius = cornerRadius > 0 ? cornerRadius : REEDRadius.tile
        return FileImage(url: coverURL, contentMode: .fill, targetPointSize: targetPointSize) { _ in
            fallback
        }
        .background(Fallback.self == EmptyView.self ? REEDColor.imagePlaceholder : Color.clear)
        .overlay {
            if showsVignette, side == nil, size == nil {
                REEDCardVignette(cornerRadius: vignetteRadius)
            }
        }
        .clipShape(clipShape)
    }
}

extension CoverImage where Fallback == EmptyView {
    init(
        cover: Cover,
        cornerRadius: CGFloat = REEDRadius.concentric(REEDRadius.tile, inset: REEDMetrics.cardPadding),
        side: CGFloat? = nil
    ) {
        self.init(cover: cover, cornerRadius: cornerRadius, side: side) {
            EmptyView()
        }
    }
}

extension LibraryItem.Kind {
    var badge: String? {
        switch self {
        case .article:
            nil
        case .video:
            "play.fill"
        case .book:
            "book.closed"
        case .link:
            "arrow.up.right"
        case .hub:
            "rectangle.stack"
        }
    }
}

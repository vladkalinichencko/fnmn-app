import REEDCore
import SwiftUI
import UIKit

struct ItemGrid: View {
    let items: [LibraryItem]
    var album: String?
    var query = ""
    var dimmed = false

    var body: some View {
        CardColumns(items: items, idealWidth: 170) { item in
            ItemTile(item: item, album: album, query: query, dimmed: dimmed)
        }
    }
}

struct ItemTile: View {
    let item: LibraryItem
    var album: String?
    var query = ""
    var dimmed = false
    var collectionLabel: String?
    var matchedExcerpt: String?
    var matchedSpans: [TextSpan] = []
    var onOpen: (() -> Void)?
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
        let bottomCaptionPadding = (displayedProgress ?? 0) > 0
            ? ProgressLine.clearance - (Tokens.tilePadding - 2)
            : 0
        let tileShape = RoundedRectangle(cornerRadius: Tokens.tileRadius, style: .continuous)

        return Color.clear
            .aspectRatio(Tokens.tileAspect, contentMode: .fit)
            .overlay {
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
            }
            .overlay {
                LinearGradient(stops: Self.fade, startPoint: .center, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    header(job)
                    title.lineLimit(3)
                    if let collectionLabel, !collectionLabel.isEmpty {
                        Label(collectionLabel, systemImage: "rectangle.stack")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Tokens.metaText)
                            .lineLimit(1)
                    }
                    if let activeImportJob = job {
                        JobStatus(phase: activeImportJob.phase)
                    }
                }
                .padding(Tokens.tilePadding - 2)
                .padding(.bottom, bottomCaptionPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .progressLine(
                    displayedProgress,
                    cornerRadius: Tokens.captionRadius,
                    color: job == nil ? Tokens.accent : .secondary
                )
                .glassEffect(.regular, in: .rect(cornerRadius: Tokens.captionRadius, style: .continuous))
                .padding(Tokens.captionInset)
            }
            .clipShape(tileShape)
            .plate(in: tileShape)
            .contentShape(tileShape)
    }

    private var excerptBackdrop: some View {
        ZStack(alignment: .topLeading) {
            Tokens.plateTint
            if let matchedExcerpt, !matchedExcerpt.isEmpty {
                Text(AttributedString.highlighted(matchedExcerpt, spans: matchedSpans))
                    .font(.callout)
                    .foregroundStyle(Tokens.metaText)
                    .lineSpacing(2)
                    .lineLimit(8)
                    .multilineTextAlignment(.leading)
                    .padding(Tokens.tilePadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let itemExcerpt = item.excerpt, !itemExcerpt.isEmpty {
                itemText(itemExcerpt, matching: query)
                    .font(.callout)
                    .foregroundStyle(Tokens.metaText)
                    .lineSpacing(2)
                    .lineLimit(8)
                    .multilineTextAlignment(.leading)
                    .padding(Tokens.tilePadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let sourceName = item.source?.name {
                Text(sourceName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Tokens.metaText)
                    .padding(Tokens.tilePadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private static let fade: [Gradient.Stop] = (0 ... 12).map { stepIndex in
        let normalizedStep = Double(stepIndex) / 12
        let smoothOpacity = normalizedStep * normalizedStep * (3 - 2 * normalizedStep)
        return Gradient.Stop(color: Tokens.plateTint.opacity(smoothOpacity), location: normalizedStep)
    }

    private var title: some View {
        itemText(item.title, matching: query)
            .font(.title3.weight(.black))
            .foregroundStyle(dimmed ? Tokens.metaText : .primary)
            .lineLimit(4)
            .multilineTextAlignment(.leading)
    }

    private func header(_ job: ImportJob?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            if let addedDate = item.addedAt {
                Text(addedDate.formatted(date: .numeric, time: .omitted))
            } else if let materialSource = item.source {
                Text(materialSource.name)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let badgeSymbol = job?.symbol ?? item.kind.badge {
                Image(systemName: badgeSymbol)
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Tokens.metaText)
    }

    private func open() {
        if let onOpen {
            onOpen()
            return
        }
        ItemOpener(library: library, navigation: navigation, openURL: openURL).open(item)
    }

    private func tap() {
        if let selection, selection.isSelecting {
            selection.toggle(item.id)
        } else {
            open()
        }
    }
}

@MainActor
struct ItemOpener {
    let library: LibraryModel
    let navigation: WindowNavigation
    let openURL: OpenURLAction

    func open(_ item: LibraryItem) {
        if item.kind == .link || item.kind == .hub {
            switch library.original(of: item.id, page: item.originalURL) {
            case let .web(webURL)?:
                openURL(webURL)
            case let .file(fileURL)?:
                Task {
                    await library.preview(fileURL)
                }
            case nil:
                break
            }
        } else {
            navigation.open(.item(item.id))
        }
    }
}

struct MenuEntry: Equatable {
    var id: String
    var kind: LibraryItem.Kind
    var title: String
    var originalURL: URL?

    init(_ item: LibraryItem) {
        id = item.id
        kind = item.kind
        title = item.title
        originalURL = item.originalURL
    }

    init(id: String, kind: LibraryItem.Kind, title: String = "", originalURL: URL?) {
        self.id = id
        self.kind = kind
        self.title = title
        self.originalURL = originalURL
    }
}

struct ItemMenuFacts: Equatable {
    var job: ImportJob? = nil
    var hasOriginal = false
    var status: ItemStatus = .unread
    var archived = false
    var removable = false
}

struct ItemMenuPlan: Equatable {
    var jobs: [ImportJob] = []
    var formattable: [MenuEntry] = []
    var readable: [MenuEntry] = []
    var started: [MenuEntry] = []
    var markRead = false
    var removable: [MenuEntry] = []
    var archive = false
    var single: MenuEntry?
}

func itemMenuPlan(items: [MenuEntry], facts: (MenuEntry) -> ItemMenuFacts) -> ItemMenuPlan {
    var menuPlan = ItemMenuPlan()
    menuPlan.jobs = items.compactMap { menuEntry in
        facts(menuEntry).job
    }
    menuPlan.formattable = items.filter { menuEntry in
        let entryFacts = facts(menuEntry)
        return menuEntry.kind == .link && entryFacts.hasOriginal && entryFacts.job == nil
    }
    menuPlan.readable = items.filter { menuEntry in
        menuEntry.kind != .link && menuEntry.kind != .hub
    }
    menuPlan.started = menuPlan.readable.filter { menuEntry in
        facts(menuEntry).status.isStarted
    }
    menuPlan.markRead = !menuPlan.readable.isEmpty && !menuPlan.readable.allSatisfy { menuEntry in
        facts(menuEntry).status.isRead
    }
    menuPlan.removable = items.filter { menuEntry in
        facts(menuEntry).removable
    }
    menuPlan.archive = !items.isEmpty && !items.allSatisfy { menuEntry in
        facts(menuEntry).archived
    }
    menuPlan.single = items.count == 1 ? items[0] : nil
    return menuPlan
}

struct ItemActions: View {
    let items: [LibraryItem]
    var album: String?
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(\.itemSelection) private var selection

    var body: some View {
        let menuPlan = itemMenuPlan(items: items.map(MenuEntry.init)) { menuEntry in
            ItemMenuFacts(
                job: imports.job(of: menuEntry.id),
                hasOriginal: library.original(of: menuEntry.id, page: menuEntry.originalURL) != nil,
                status: library.progress.status(of: menuEntry.id),
                archived: library.snapshot.isArchived(menuEntry.id),
                removable: album.map { collectionName in
                    library.snapshot.albums(of: menuEntry.id).contains(collectionName)
                } ?? false
            )
        }

        if items.count == 1, let selection, let singleItem = items.first {
            let isSelected = selection.contains(singleItem.id)
            Button(
                isSelected ? "Deselect" : "Select Multiple",
                systemImage: isSelected ? "circle" : "checkmark.circle"
            ) {
                selection.toggleFromMenu(singleItem.id)
            }
            Divider()
        }

        ForEach(menuPlan.jobs) { importJob in
            JobActions(job: importJob)
            Divider()
        }

        if !menuPlan.formattable.isEmpty {
            Button("Format Again", systemImage: "arrow.clockwise") {
                for formattableEntry in menuPlan.formattable {
                    formatAgain(formattableEntry)
                }
                finishBatch()
            }
            Divider()
        }

        Button("Add to Collection…", systemImage: "rectangle.stack.badge.plus") {
            dialogs.send(.pickAlbum(itemIDs: items.map(\.id)))
            finishBatch()
        }

        if let album, !menuPlan.removable.isEmpty {
            Button("Remove from Collection", systemImage: "rectangle.stack.badge.minus") {
                Task {
                    for removableEntry in menuPlan.removable {
                        await library.apply(.removeFromCollection(album, itemID: removableEntry.id))
                    }
                    finishBatch()
                }
            }
        }

        if !menuPlan.readable.isEmpty {
            Button(
                menuPlan.markRead ? "Mark as Read" : "Mark as Unread",
                systemImage: menuPlan.markRead ? "checkmark.circle" : "circle"
            ) {
                for readableEntry in menuPlan.readable {
                    library.apply(.setRead(menuPlan.markRead, itemID: readableEntry.id))
                }
                Task {
                    for readableEntry in menuPlan.readable {
                        await library.apply(.setArchived(menuPlan.markRead, itemID: readableEntry.id))
                    }
                    finishBatch()
                }
            }
            if !menuPlan.started.isEmpty {
                Button("Remove from Continue", systemImage: "arrow.counterclockwise") {
                    for startedEntry in menuPlan.started {
                        library.apply(.reset(itemID: startedEntry.id))
                    }
                    finishBatch()
                }
            }
        }

        if let singleEntry = menuPlan.single {
            Button("Rename", systemImage: "pencil") {
                dialogs.sendAfterMenu(.renameMaterial(itemID: singleEntry.id, title: singleEntry.title))
            }
        }
        if let singleEntry = menuPlan.single, let originalPageURL = singleEntry.originalURL {
            ShareLink(item: originalPageURL)
        }
        if let singleEntry = menuPlan.single {
            OpenOriginalButton(itemID: singleEntry.id, page: singleEntry.originalURL)
        }

        Button(menuPlan.archive ? "Archive" : "Unarchive", systemImage: "archivebox") {
            Task {
                for libraryItem in items {
                    await library.apply(.setArchived(menuPlan.archive, itemID: libraryItem.id))
                }
                finishBatch()
            }
        }
        Button("Delete", systemImage: "trash", role: .destructive) {
            dialogs.sendAfterMenu(.confirmDelete(itemIDs: items.map(\.id)))
            finishBatch()
        }
    }

    private func finishBatch() {
        if items.count > 1 {
            selection?.end()
        }
    }

    private func formatAgain(_ entry: MenuEntry) {
        guard let originalSource = library.original(of: entry.id, page: entry.originalURL) else {
            return
        }
        switch originalSource {
        case let .web(webURL):
            imports.send(.submit(.link(webURL), id: UUID()))
        case let .file(fileURL):
            imports.send(.submit(.file(fileURL), id: UUID()))
        }
    }
}

struct JobActionPlan: Equatable {
    let retryTitle: String?
    let retrySymbol: String?
    let developerReport: String?
    let duplicateItemID: String?
    let canStopWaiting: Bool
    let canCancelOnServer: Bool
    let canDismiss: Bool

    init(job: ImportJob) {
        switch job.phase {
        case let .failed(issue, _, serverJobID):
            let isCaptionsRetry: Bool
            if issue.retryAction == .captions {
                isCaptionsRetry = true
            } else if case .retryCaptions = job.input {
                isCaptionsRetry = true
            } else {
                isCaptionsRetry = false
            }
            if isCaptionsRetry {
                retryTitle = "Retry Captions"
                retrySymbol = "captions.bubble"
            } else {
                retryTitle = "Try Again"
                retrySymbol = "arrow.clockwise"
            }
            developerReport = issue.developerReport
            duplicateItemID = nil
            canStopWaiting = false
            canCancelOnServer = serverJobID != nil
            canDismiss = true
        case let .stopped(_, serverJobID):
            retryTitle = "Resume"
            retrySymbol = "arrow.clockwise"
            developerReport = nil
            duplicateItemID = nil
            canStopWaiting = false
            canCancelOnServer = serverJobID != nil
            canDismiss = true
        case let .duplicate(itemID, _):
            retryTitle = nil
            retrySymbol = nil
            developerReport = nil
            duplicateItemID = itemID
            canStopWaiting = false
            canCancelOnServer = false
            canDismiss = true
        case let .preparing(_, _, serverJobID):
            retryTitle = nil
            retrySymbol = nil
            developerReport = nil
            duplicateItemID = nil
            canStopWaiting = true
            canCancelOnServer = serverJobID != nil
            canDismiss = false
        }
    }
}

struct PreparingTile: View {
    let job: ImportJob
    var item: LibraryItem?

    var body: some View {
        TileCard(progress: job.fraction, color: .secondary) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: job.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Tokens.metaText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Text(item?.title ?? job.title)
                    .font(.title3.weight(.black))
                    .lineLimit(3)
                Spacer(minLength: 0)
                JobStatus(phase: job.phase)
                JobInlineActions(job: job, compact: true)
            }
        }
        .contextMenu {
            JobActions(job: job)
        }
    }
}

struct JobStatus: View {
    let phase: ImportJob.Phase

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch phase {
            case let .preparing(importStep, _, _):
                if importStep.fraction == nil {
                    ProgressView()
                        .controlSize(.mini)
                        .progressViewStyle(GraySpinner())
                }
                Text(importStep.text)
                    .foregroundStyle(Tokens.metaText)
                    .lineLimit(1)
            case let .failed(issue, _, _):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Tokens.accent)
                Text(issue.summary)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
            case .stopped:
                Text("Stopped waiting")
                    .foregroundStyle(Tokens.metaText)
                    .lineLimit(1)
            case let .duplicate(_, notice):
                Text(notice)
                    .foregroundStyle(Tokens.metaText)
                    .lineLimit(2)
            }
        }
        .font(.subheadline.weight(.medium))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct JobInlineActions: View {
    let job: ImportJob
    var compact = false
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation
    @State private var copiedError = false

    var body: some View {
        let plan = JobActionPlan(job: job)
        let hasPrimaryAction = plan.retryTitle != nil || plan.duplicateItemID != nil || plan.developerReport != nil

        if hasPrimaryAction {
            HStack(spacing: 8) {
                if let retryTitle = plan.retryTitle, let retrySymbol = plan.retrySymbol {
                    Button {
                        imports.send(.retry(job.id))
                    } label: {
                        Label(retryTitle, systemImage: retrySymbol)
                            .lineLimit(1)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Tokens.accent)
                    .controlSize(.small)
                }

                if let duplicateItemID = plan.duplicateItemID {
                    Button {
                        navigation.open(.item(duplicateItemID))
                        imports.send(.dismiss(job.id))
                    } label: {
                        Label("Open Existing", systemImage: "arrow.up.right")
                            .lineLimit(1)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Tokens.accent)
                    .controlSize(.small)
                }

                if let report = plan.developerReport {
                    Button {
                        UIPasteboard.general.string = report
                        copiedError = true
                    } label: {
                        if compact {
                            Image(systemName: copiedError ? "checkmark" : "doc.on.doc")
                                .accessibilityLabel("Copy Error Details")
                        } else {
                            Label(
                                copiedError ? "Copied" : "Copy Error Details",
                                systemImage: copiedError ? "checkmark" : "doc.on.doc"
                            )
                            .lineLimit(1)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if plan.canDismiss {
                    Button {
                        imports.send(.dismiss(job.id))
                    } label: {
                        Image(systemName: "xmark")
                            .accessibilityLabel("Dismiss")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.top, 2)
        }
    }
}

struct JobActions: View {
    let job: ImportJob
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation

    var body: some View {
        let plan = JobActionPlan(job: job)

        if let retryTitle = plan.retryTitle, let retrySymbol = plan.retrySymbol {
            Button(retryTitle, systemImage: retrySymbol) {
                imports.send(.retry(job.id))
            }
        }
        if let duplicateItemID = plan.duplicateItemID {
            Button("Open Existing", systemImage: "arrow.up.right") {
                navigation.open(.item(duplicateItemID))
                imports.send(.dismiss(job.id))
            }
        }
        if let report = plan.developerReport {
            Button("Copy Error Details", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = report
            }
        }
        if plan.canStopWaiting {
            Button("Stop Waiting", systemImage: "stop.circle") {
                imports.send(.stopWaiting(job.id))
            }
        }
        if plan.canCancelOnServer {
            Button("Cancel on Server", systemImage: "xmark.circle", role: .destructive) {
                imports.send(.cancelOnServer(job.id))
            }
        }
        if plan.canDismiss {
            Button("Dismiss", systemImage: "xmark") {
                imports.send(.dismiss(job.id))
            }
        }
    }
}

struct WarningBanner: View {
    let warning: UserFacingIssue
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @State private var copiedError = false

    private var captionRetryVideo: LibraryItem? {
        guard warning.retryAction == .captions else {
            return nil
        }
        return library.queries.items.first { item in
            item.kind == .video && item.originalURL != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.top, 2)
                Text(warning.summary)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    imports.dismissWarning(warning)
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Tokens.metaText)
                        .accessibilityLabel("Dismiss Warning")
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                if let video = captionRetryVideo, let videoURL = video.originalURL {
                    Button {
                        imports.dismissWarning(warning)
                        imports.send(.submit(.retryCaptions(itemID: video.id, url: videoURL), id: UUID()))
                    } label: {
                        Label("Retry Captions", systemImage: "captions.bubble")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Tokens.accent)
                    .controlSize(.small)
                } else if warning.retryAction == .sync {
                    Button {
                        imports.dismissWarning(warning)
                        Task {
                            await library.syncWithOtherDevices()
                        }
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Tokens.accent)
                    .controlSize(.small)
                }

                Button {
                    UIPasteboard.general.string = warning.developerReport
                    copiedError = true
                } label: {
                    Label(
                        copiedError ? "Copied" : "Copy Error Details",
                        systemImage: copiedError ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .plate(cornerRadius: Tokens.plateRadius)
    }
}

struct TileCard<Content: View>: View {
    let progress: Double?
    let color: Color
    let content: Content

    init(progress: Double? = nil, color: Color = Tokens.accent, @ViewBuilder content: () -> Content) {
        self.progress = progress
        self.color = color
        self.content = content()
    }

    var body: some View {
        content
            .padding(Tokens.tilePadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .aspectRatio(Tokens.tileAspect, contentMode: .fit)
            .progressLine(progress, cornerRadius: Tokens.tileRadius, color: color)
            .plate(cornerRadius: Tokens.tileRadius)
            .contentShape(.rect(cornerRadius: Tokens.tileRadius, style: .continuous))
    }
}

struct CoverImage<Fallback: View>: View {
    let cover: Cover
    var cornerRadius: CGFloat
    var side: CGFloat?
    let fallback: Fallback
    @Environment(LibraryModel.self) private var library
    @Environment(\.displayScale) private var displayScale
    @State private var viewSize = CGSize.zero
    @State private var renderedImage: UIImage?
    @State private var loadedURL: URL?

    init(
        cover: Cover,
        cornerRadius: CGFloat = Tokens.concentric(Tokens.tileRadius, inset: Tokens.tilePadding),
        side: CGFloat? = nil,
        @ViewBuilder fallback: () -> Fallback
    ) {
        self.cover = cover
        self.cornerRadius = cornerRadius
        self.side = side
        self.fallback = fallback()
    }

    var body: some View {
        if let side {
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

    private var picture: some View {
        Color.clear
            .background(Fallback.self == EmptyView.self ? Color.secondary.opacity(0.1) : Color.clear)
            .overlay {
                if let renderedImage {
                    Image(uiImage: renderedImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    fallback
                }
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { measuredSize in
                viewSize = measuredSize
            }
            .task(id: thumbnailRequest) {
                guard thumbnailRequest.pixels.width > 0, thumbnailRequest.pixels.height > 0 else {
                    return
                }
                if loadedURL != thumbnailRequest.url {
                    renderedImage = nil
                }
                let decodedImage = await ImageFiles.picture(
                    at: thumbnailRequest.url,
                    covering: thumbnailRequest.pixels
                )
                guard !Task.isCancelled else {
                    return
                }
                loadedURL = thumbnailRequest.url
                renderedImage = decodedImage
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }

    private var thumbnailRequest: Request {
        func alignedPixels(_ points: CGFloat) -> CGFloat {
            ((points * displayScale) / 128).rounded(.up) * 128
        }

        return Request(
            url: coverURL,
            pixels: CGSize(
                width: alignedPixels(viewSize.width),
                height: alignedPixels(viewSize.height)
            )
        )
    }

    private struct Request: Equatable {
        let url: URL
        let pixels: CGSize
    }
}

extension CoverImage where Fallback == EmptyView {
    init(
        cover: Cover,
        cornerRadius: CGFloat = Tokens.concentric(Tokens.tileRadius, inset: Tokens.tilePadding),
        side: CGFloat? = nil
    ) {
        self.init(cover: cover, cornerRadius: cornerRadius, side: side) {
            EmptyView()
        }
    }
}

extension ImportJob {
    var symbol: String {
        switch phase {
        case let .preparing(importStep, _, _):
            importStep.symbol
        case .failed:
            "exclamationmark.triangle"
        case .stopped:
            "pause.circle"
        case .duplicate:
            "checkmark.circle"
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

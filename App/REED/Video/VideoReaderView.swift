import PlateViewer
import REEDCore
import REEDDesignSystem
import SwiftUI

private struct DownloadTaskID: Equatable {
    let file: URL
    let retryToken: Int
}

struct VideoReaderView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ServerLink.self) private var server
    @Environment(ImportJobs.self) private var imports
    @Environment(\.scenePhase) private var scenePhase
    let video: VideoCoordinator
    private var hasCaptions: Bool {
        !video.cues.isEmpty
    }

    private var package: ImportPackage {
        video.package
    }

    private var materialID: String {
        package.material.id
    }

    private var playback: VideoPlayback {
        VideoPlayback.of(
            mediaURL: package.blocks.first { $0.kind == .video }?.mediaURL,
            sourceURL: package.material.sourceURL
        )
    }

    private var downloadJob: ImportJob? {
        imports.jobs.first { job in
            if case let .videoFile(itemID, _) = job.input {
                return itemID == materialID
            }
            return false
        }
    }

    private var captionsJob: ImportJob? {
        imports.jobs.first { job in
            switch job.input {
            case let .refresh(itemID, _), let .retryCaptions(itemID, _):
                return itemID == materialID
            default:
                return false
            }
        }
    }

    var body: some View {
        let showsCaptions = hasCaptions && video.state.showsCaptions

        GeometryReader { proxy in
            let containerSize = CGSize(
                width: max(proxy.size.width, 0),
                height: max(proxy.size.height, 0)
            )
            let layout = VideoStageLayout.compute(
                containerSize: containerSize,
                aspectRatio: video.state.aspectRatio,
                showsCaptions: showsCaptions,
                gutter: REEDSpacing.gutter
            )

            ZStack(alignment: .topLeading) {
                if showsCaptions {
                    captions
                        .contentMargins(
                            .top,
                            layout.isSideBySide ? 0 : layout.portraitHeaderHeight + REEDSpacing.gap,
                            for: .scrollContent
                        )
                        .contentMargins(
                            .top,
                            layout.isSideBySide ? 0 : layout.portraitHeaderHeight,
                            for: .scrollIndicators
                        )
                        .frame(
                            width: layout.captionsColumnWidth,
                            height: containerSize.height
                        )
                        .padding(.leading, layout.isSideBySide ? layout.stageColumnWidth : 0)
                        .transition(.opacity)
                }

                stage(size: layout.stageSize)
                    .frame(
                        width: layout.stageColumnWidth,
                        height: layout.isSideBySide || !showsCaptions
                            ? containerSize.height
                            : layout.portraitHeaderHeight,
                        alignment: .center
                    )
            }
            .frame(width: containerSize.width, height: containerSize.height, alignment: .topLeading)
            .animation(REEDMotion.smooth, value: video.state.aspectRatio)
            .animation(REEDMotion.smooth, value: showsCaptions)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(ReaderAppearanceModifier())
        .navigationTitle(library.queries.item(package.material.id)?.title ?? package.material.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Toggle(
                video.state.showsCaptions ? "Hide Captions" : "Show Captions",
                systemImage: "captions.bubble",
                isOn: hasCaptions ? video.binding(\.showsCaptions, send: VideoAction.showCaptions) : .constant(false)
            )
            .disabled(!hasCaptions)

            Menu {
                videoMenu
            } label: {
                Label("More", systemImage: "ellipsis")
                    .foregroundStyle(.primary)
            }
        }
        .onDisappear {
            video.send(.left)
        }
        .onChange(of: video.state.seekError) { _, issue in
            if let issue {
                library.reportFailure(title: "Couldn’t seek", message: issue.summary, issue: issue)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                video.send(.left)
            }
        }
        .task {
            _ = server.savedConnection()
        }
        .task(id: youTubeAspectTaskID) {
            guard let videoID = youTubeAspectTaskID else {
                return
            }
            if let data = await YouTubeOEmbedClient.fetchData(videoID: videoID),
               let aspectRatio = YouTubeEmbedView.aspectRatio(fromOEmbedData: data) {
                video.send(.aspectRatio(aspectRatio))
            }
        }
    }

    private var youTubeAspectTaskID: String? {
        guard source == .embed, case let .youTube(videoID) = playback else {
            return nil
        }
        return videoID
    }

    @ViewBuilder
    private var videoMenu: some View {
        ReaderAppearanceControls()

        if library.originalFile(materialID) != nil {
            Button("Remove Download", systemImage: "trash") {
                library.send(.removeOriginal(materialID))
            }
        } else if !Features.videoDownload {
            EmptyView()
        } else if let downloadJob {
            switch downloadJob.phase {
            case let .preparing(step, _, _):
                Text(step.text)
            case let .failed(issue, _, _):
                Button("Try Download Again", systemImage: "arrow.clockwise") {
                    imports.send(.retry(downloadJob.id))
                }
                Text(issue.summary)
            case .stopped:
                Button("Resume Download", systemImage: "arrow.clockwise") {
                    imports.send(.retry(downloadJob.id))
                }
            case .duplicate:
                JobStatus(phase: downloadJob.phase)
            }
        } else if let sourceURL = package.material.sourceURL {
            Button("Download", systemImage: "arrow.down.circle") {
                imports.send(.submit(.videoFile(itemID: materialID, url: sourceURL), id: UUID()))
            }
        }

        if !hasCaptions, let sourceURL = package.material.sourceURL, YouTube.videoID(in: sourceURL) != nil {
            refreshSubtitles(page: sourceURL)
        }

        OpenOriginalButton(itemID: materialID, page: package.material.sourceURL)
    }

    @ViewBuilder
    private func refreshSubtitles(page: URL) -> some View {
        if let captionsJob {
            switch captionsJob.phase {
            case let .preparing(step, _, _):
                Text(step.text)
            case let .failed(issue, _, _):
                Button("Try Captions Again", systemImage: "arrow.clockwise") {
                    imports.send(.retry(captionsJob.id))
                }
                Text(issue.summary)
            case .stopped:
                Button("Resume Captions", systemImage: "arrow.clockwise") {
                    imports.send(.retry(captionsJob.id))
                }
            case .duplicate:
                JobStatus(phase: captionsJob.phase)
            }
        } else {
            Button("Reload Subtitles", systemImage: "captions.bubble") {
                imports.send(.submit(.retryCaptions(itemID: materialID, url: page), id: UUID()))
            }
        }
    }

    private func stage(size: CGSize) -> some View {
        player
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: REEDRadius.plate, style: .continuous))
            .reedSurface(.plate(cornerRadius: REEDRadius.plate))
    }

    @ViewBuilder
    private var player: some View {
        let video = video
        switch source {
        case let .coming(file):
            VideoPlaceholder {
                if let downloadIssue = video.downloadIssue {
                    REEDStateMessage(
                        "Couldn’t Download Video",
                        systemImage: "exclamationmark.triangle",
                        message: downloadIssue.summary,
                        placement: .embedded
                    ) {
                        Button("Retry", systemImage: "arrow.clockwise") {
                            video.downloadRetryToken += 1
                        }
                        .reedSystemButton(prominent: true)
                    }
                } else {
                    REEDLoadingView()
                }
            }
            .task(id: DownloadTaskID(file: file, retryToken: video.downloadRetryToken)) {
                await video.download(file)
            }
        case let .local(file):
            SystemPlayer(
                url: file,
                start: video.start,
                pendingSeek: video.state.pendingSeek,
                onSeekDone: { seekID in
                    video.send(.seekCompleted(id: seekID))
                },
                onSeekFailed: { seekID, message in
                    video.send(.seekFailed(id: seekID, message: message))
                },
                onSeconds: { seconds in
                    video.send(.played(seconds))
                },
                onPause: {
                    video.send(.paused)
                },
                onAspectRatio: { aspectRatio in
                    video.send(.aspectRatio(aspectRatio))
                }
            )
        case .embed:
            ZStack {
                switch playback {
                case let .youTube(id):
                    if let origin = server.connection?.endpoint {
                        YouTubeEmbedView(
                            videoID: id,
                            origin: origin,
                            start: video.start,
                            retryToken: video.state.embedRetryToken,
                            pendingSeek: video.state.pendingSeek,
                            phase: video.state.embed,
                            onSeekDone: { seekID in
                                video.send(.seekCompleted(id: seekID))
                            },
                            onSeekFailed: { seekID, message in
                                video.send(.seekFailed(id: seekID, message: message))
                            },
                            onPhase: { nextPhase in
                                video.send(.embed(nextPhase))
                            },
                            onSeconds: { seconds in
                                video.send(.played(seconds))
                            },
                            onPause: {
                                video.send(.paused)
                            }
                        )
                        .opacity(video.state.embed == .ready ? 1 : 0)
                    }
                case let .stream(url):
                    SystemPlayer(
                        url: url,
                        start: video.start,
                        pendingSeek: video.state.pendingSeek,
                        onSeekDone: { seekID in
                            video.send(.seekCompleted(id: seekID))
                        },
                        onSeekFailed: { seekID, message in
                            video.send(.seekFailed(id: seekID, message: message))
                        },
                        onSeconds: { seconds in
                            video.send(.played(seconds))
                        },
                        onPause: {
                            video.send(.paused)
                        },
                        onAspectRatio: { aspectRatio in
                            video.send(.aspectRatio(aspectRatio))
                        }
                    )
                case .unavailable:
                    EmptyView()
                }
                switch playerPhase {
                case .loading:
                    VideoPlaceholder {
                        REEDLoadingView()
                    }
                case .ready:
                    EmptyView()
                case let .failed(message):
                    VideoPlaceholder {
                        REEDStateMessage(
                            "Video Unavailable",
                            systemImage: "play.slash",
                            message: playerPhase.issue?.summary ?? message,
                            placement: .embedded
                        ) {
                            if canRetryEmbed {
                                Button("Retry", systemImage: "arrow.clockwise") {
                                    video.send(.retryEmbed)
                                }
                                .reedSystemButton(prominent: true)
                            }
                        }
                    }
                }
            }
        }
    }

    private var canRetryEmbed: Bool {
        if case .youTube = playback, server.connection != nil {
            return true
        }
        return false
    }

    private var source: VideoSource {
        VideoSource.of(original: library.originalFile(materialID), downloading: video.downloading, onDevice: CloudFolder.isLocal)
    }

    private var playerPhase: EmbedPhase {
        switch playback {
        case .youTube:
            guard server.hasReadConnection else {
                return .loading
            }
            guard server.connection != nil else {
                return .failed("Connect Companion in Settings to play here")
            }
            return video.state.embed
        case .stream:
            return .ready
        case .unavailable:
            return .failed("This video has no playable source")
        }
    }

    private var captions: some View {
        CaptionsList(video: video, itemID: package.material.id)
    }
}

private struct CaptionsList: View {
    let video: VideoCoordinator
    let itemID: String
    @Environment(LibraryModel.self) private var library
    @AppStorage(ReaderAppearance.fontKey) private var readerFont = ReaderFont.system

    private var followCueID: String? {
        switch video.state.transcript {
        case .synced:
            video.cues.indices.contains(video.state.activeIndex)
                ? video.cues[video.state.activeIndex].id
                : nil
        case .browsing:
            nil
        case let .noting(cueIndex):
            video.cues.indices.contains(cueIndex)
                ? video.cues[cueIndex].id
                : nil
        }
    }

    var body: some View {
        let activeCueIndex = video.state.activeIndex
        let plateMode = video.plateMode
        let annotationsByCue = library.queries.annotations(for: itemID)

        PlateScrollList(
            items: video.cues,
            followID: followCueID,
            followAnchor: .center,
            onScrollInteract: {
                video.send(.scrolledByHand)
            }
        ) { cue in
            CuePlateRow(
                cue: cue,
                itemID: itemID,
                isCurrent: cue.index == activeCueIndex,
                isPast: cue.index < activeCueIndex,
                isNoting: plateMode == .noting(cue.index),
                annotations: annotationsByCue[cue.index] ?? [],
                readerFont: readerFont
            )
            .equatable()
        }
        .environment(video)
    }
}

private struct CuePlateRow: View, Equatable {
    let cue: VideoCue
    let itemID: String
    let isCurrent: Bool
    let isPast: Bool
    let isNoting: Bool
    let annotations: [Annotation]
    let readerFont: ReaderFont

    var body: some View {
        CuePlateBody(
            cue: cue,
            itemID: itemID,
            isCurrent: isCurrent,
            isPast: isPast,
            isNoting: isNoting,
            annotations: annotations,
            readerFont: readerFont
        )
    }
}

private struct CuePlateBody: View {
    let cue: VideoCue
    let itemID: String
    let isCurrent: Bool
    let isPast: Bool
    let isNoting: Bool
    let annotations: [Annotation]
    let readerFont: ReaderFont
    @Environment(VideoCoordinator.self) private var video

    var body: some View {
        PlateView(
            blockIndex: cue.index,
            isNoting: isNoting,
            annotations: annotations,
            host: video,
            readShare: isPast ? 1 : 0
        ) {
            Button {
                video.send(.jumped(toCue: cue.index))
            } label: {
                CueRow(cue: cue, current: isCurrent, readerFont: readerFont)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") {
                    ClipboardAdapter.copy(cue.text)
                }
            }
        }
    }
}

private struct CueRow: View {
    let cue: VideoCue
    let current: Bool
    let readerFont: ReaderFont
    @Environment(\.readerTextScale) private var textScale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(cue.formattedTime)
                .font(current ? .caption.monospacedDigit().bold() : .caption.monospacedDigit())
                .foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(minWidth: 36, alignment: .trailing)
            Text(cue.text)
                .font(
                    current
                        ? readerFont.font(.body, scale: textScale).bold()
                        : readerFont.font(.body, scale: textScale)
                )
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
    }
}

private struct VideoPlaceholder<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(content: content)
    }
}

import AVKit
import REEDCore
import SwiftUI
import WebKit
import REEDDesignSystem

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
            if let aspectRatio = await YouTubeEmbedView.fetchAspectRatio(videoID: videoID) {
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
        ReaderAppearanceControls(showsColumn: false)

        if library.originalFile(materialID) != nil {
            Button("Remove Download", systemImage: "trash") {
                Task {
                    await library.removeOriginal(of: materialID)
                }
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
                    VStack(spacing: REEDSpacing.gap) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        Text(downloadIssue.summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Retry", systemImage: "arrow.clockwise") {
                            video.downloadRetryToken += 1
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding()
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
                        VStack(spacing: REEDSpacing.gap) {
                            Image(systemName: "play.fill")
                                .font(.largeTitle)
                                .foregroundStyle(.tertiary)
                            Text(playerPhase.issue?.summary ?? message)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            if canRetryEmbed {
                                Button("Retry", systemImage: "arrow.clockwise") {
                                    video.send(.retryEmbed)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding()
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
            target: { cue.target(in: itemID) },
            send: { video.send(.plate($0)) },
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
                    UIPasteboard.general.string = cue.text
                }
            }
        }
    }
}

private struct CueRow: View {
    let cue: VideoCue
    let current: Bool
    let readerFont: ReaderFont

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(cue.formattedTime)
                .font(current ? .caption.monospacedDigit().bold() : .caption.monospacedDigit())
                .foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(minWidth: 36, alignment: .trailing)
            Text(cue.text)
                .font(current ? readerFont.font(.body).bold() : readerFont.font(.body))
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

private struct SystemPlayer: UIViewControllerRepresentable {
    let url: URL
    let start: Double
    let pendingSeek: VideoSeek?
    let onSeekDone: @MainActor (Int) -> Void
    let onSeekFailed: @MainActor (Int, String) -> Void
    let onSeconds: @MainActor (Double) -> Void
    let onPause: @MainActor () -> Void
    let onAspectRatio: @MainActor (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)

        let player = AVPlayer(url: url)
        player.seek(
            to: CMTime(seconds: start, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )

        let controller = AVPlayerViewController()
        controller.player = player
        controller.videoGravity = .resizeAspect
        controller.allowsPictureInPicturePlayback = true
        controller.view.backgroundColor = .clear
        context.coordinator.observe(
            player,
            seconds: onSeconds,
            paused: onPause,
            aspectRatio: onAspectRatio
        )
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        guard let seek = pendingSeek,
              context.coordinator.lastDispatchedSeekID != seek.id,
              let player = controller.player else {
            return
        }
        context.coordinator.lastDispatchedSeekID = seek.id
        let completionHandler = onSeekDone
        let failureHandler = onSeekFailed
        let seekID = seek.id
        player.seek(
            to: CMTime(seconds: seek.seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { finished in
            Task { @MainActor in
                if finished {
                    completionHandler(seekID)
                } else {
                    failureHandler(seekID, "Player interrupted the seek.")
                }
            }
        }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.stop(controller.player)
    }

    @MainActor
    final class Coordinator {
        var lastDispatchedSeekID: Int?
        private var timeObserver: Any?
        private var statusObserver: NSKeyValueObservation?
        private var presentationSizeObserver: NSKeyValueObservation?
        private var aspectRatioTask: Task<Void, Never>?

        func observe(
            _ player: AVPlayer,
            seconds: @escaping @MainActor (Double) -> Void,
            paused: @escaping @MainActor () -> Void,
            aspectRatio: @escaping @MainActor (CGFloat) -> Void
        ) {
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                queue: .main
            ) { time in
                MainActor.assumeIsolated {
                    seconds(time.seconds)
                }
            }
            statusObserver = player.observe(\.timeControlStatus) { observedPlayer, _ in
                guard observedPlayer.timeControlStatus == .paused else {
                    return
                }
                Task { @MainActor in
                    paused()
                }
            }
            presentationSizeObserver = player.currentItem?.observe(
                \.presentationSize,
                options: [.initial, .new]
            ) { observedItem, _ in
                let size = observedItem.presentationSize
                guard size.width > 0, size.height > 0 else {
                    return
                }
                let ratio = size.width / size.height
                Task { @MainActor in
                    aspectRatio(ratio)
                }
            }
            aspectRatioTask?.cancel()
            aspectRatioTask = Task {
                guard let asset = player.currentItem?.asset,
                      let videoTracks = try? await asset.loadTracks(withMediaType: .video),
                      let videoTrack = videoTracks.first,
                      !Task.isCancelled,
                      let naturalSize = try? await videoTrack.load(.naturalSize),
                      let preferredTransform = try? await videoTrack.load(.preferredTransform),
                      !Task.isCancelled else {
                    return
                }
                if let item = player.currentItem,
                   item.presentationSize.width > 0,
                   item.presentationSize.height > 0 {
                    return
                }
                let orientedSize = naturalSize.applying(preferredTransform)
                let orientedWidth = abs(orientedSize.width)
                let orientedHeight = abs(orientedSize.height)
                guard orientedWidth > 0, orientedHeight > 0 else {
                    return
                }
                aspectRatio(orientedWidth / orientedHeight)
            }
        }

        func stop(_ player: AVPlayer?) {
            aspectRatioTask?.cancel()
            aspectRatioTask = nil
            presentationSizeObserver = nil
            if let timeObserver {
                player?.removeTimeObserver(timeObserver)
            }
            statusObserver = nil
            player?.pause()
        }
    }
}

struct YouTubeEmbedView: UIViewRepresentable {
    let videoID: String
    let origin: URL
    let start: Double
    let retryToken: Int
    let pendingSeek: VideoSeek?
    let phase: EmbedPhase
    let onSeekDone: @MainActor (Int) -> Void
    let onSeekFailed: @MainActor (Int, String) -> Void
    let onPhase: @MainActor (EmbedPhase) -> Void
    let onSeconds: @MainActor (Double) -> Void
    let onPause: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(context.coordinator, name: "reed")

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = false
        webView.backgroundColor = .clear
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onSeconds = onSeconds
        context.coordinator.onPhase = onPhase
        context.coordinator.onSeekDone = onSeekDone
        context.coordinator.onSeekFailed = onSeekFailed
        context.coordinator.onPause = onPause

        if context.coordinator.loadedVideoID != videoID || context.coordinator.loadedRetryToken != retryToken {
            context.coordinator.start(videoID, retryToken: retryToken, origin: origin, start: start, in: webView)
        }

        if phase == .ready {
            if let seek = pendingSeek {
                guard context.coordinator.lastDispatchedSeekID != seek.id else {
                    return
                }
                context.coordinator.resumeAt = nil
                context.coordinator.lastDispatchedSeekID = seek.id
                let failureHandler = onSeekFailed
                let seekID = seek.id
                webView.evaluateJavaScript("window.reedSeek(\(seek.seconds), \(seekID));") { _, error in
                    Task { @MainActor in
                        if let error {
                            failureHandler(seekID, error.localizedDescription)
                        }
                    }
                }
            } else if let resumeSeconds = context.coordinator.takeResume() {
                webView.evaluateJavaScript("window.reedCue(\(resumeSeconds));")
            }
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "reed")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var loadedVideoID: String?
        var loadedRetryToken = -1
        var lastDispatchedSeekID: Int?
        var resumeAt: Double?
        var onSeconds: (@MainActor (Double) -> Void)?
        var onPhase: (@MainActor (EmbedPhase) -> Void)?
        var onSeekDone: (@MainActor (Int) -> Void)?
        var onSeekFailed: (@MainActor (Int, String) -> Void)?
        var onPause: (@MainActor () -> Void)?
        private var generation = WebGeneration()
        private var activeNavigation: WKNavigation?

        func start(_ videoID: String, retryToken: Int, origin: URL, start: Double, in webView: WKWebView) {
            loadedVideoID = videoID
            loadedRetryToken = retryToken
            lastDispatchedSeekID = nil
            resumeAt = start
            let nextGeneration = generation.next()
            activeNavigation = webView.loadHTMLString(
                page(videoID: videoID, origin: origin, start: start, generation: nextGeneration),
                baseURL: origin
            )
        }

        func takeResume() -> Double? {
            defer {
                resumeAt = nil
            }
            return resumeAt
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let messageBody = message.body as? [String: Any],
                  let messageKind = messageBody["kind"] as? String else {
                return
            }
            guard generation.accepts(messageBody["generation"] as? Int) else {
                return
            }

            switch messageKind {
            case "ready":
                onPhase?(.ready)
            case "seek":
                if let seekID = messageBody["id"] as? Int {
                    if messageBody["reached"] as? Bool == true {
                        onSeekDone?(seekID)
                    } else {
                        onSeekFailed?(seekID, "Player did not reach that timestamp.")
                    }
                }
            case "time":
                if let playbackSeconds = messageBody["seconds"] as? Double {
                    onSeconds?(playbackSeconds)
                }
            case "paused":
                onPause?()
            case "failed":
                let errorCode = messageBody["code"] ?? ""
                let recoveryHint = Features.videoDownload
                    ? "Download it or open it on YouTube."
                    : "Open it on YouTube."
                onPhase?(.failed("YouTube refused to play this video here (error \(errorCode)). \(recoveryHint)"))
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(navigation, error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(navigation, error)
        }

        private func failed(_ failedNavigation: WKNavigation?, _ error: Error) {
            guard let activeNavigation, failedNavigation === activeNavigation else {
                return
            }
            onPhase?(.failed(error.localizedDescription))
        }
    }

    private struct OEmbedDimensions: Decodable {
        let width: Double?
        let height: Double?
    }

    static func aspectRatio(fromOEmbedData data: Data) -> CGFloat? {
        guard let dimensions = try? JSONDecoder().decode(OEmbedDimensions.self, from: data),
              let width = dimensions.width,
              let height = dimensions.height,
              width > 0,
              height > 0 else {
            return nil
        }
        let ratio = CGFloat(width / height)
        guard ratio.isFinite, ratio > 0 else {
            return nil
        }
        if abs(ratio - VideoStageLayout.defaultAspectRatio) < 0.01 {
            return VideoStageLayout.defaultAspectRatio
        }
        return ratio
    }

    static func fetchAspectRatio(videoID: String) async -> CGFloat? {
        guard var components = URLComponents(string: "https://www.youtube.com/oembed") else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoID)"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            return nil
        }
        return aspectRatio(fromOEmbedData: data)
    }

    static func page(videoID: String, origin: URL, start: Double, generation: Int) -> String {
        let startAt = max(0, Int(start.rounded(.down)))
        let host = origin.scheme.map { "\($0)://\(origin.host() ?? "")" } ?? origin.absoluteString
        return """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;padding:0;background:#000;width:100%;height:100%;overflow:hidden}iframe{position:absolute;inset:0;width:100%;height:100%;border:0}</style>
        </head><body>
        <iframe id="player" referrerpolicy="strict-origin-when-cross-origin" allow="autoplay; encrypted-media; picture-in-picture" allowfullscreen
          src="https://www.youtube.com/embed/\(videoID)?enablejsapi=1&playsinline=1&rel=0&start=\(startAt)&origin=\(host)"></iframe>
        <script>
        function post(payload){ payload.generation = \(generation); window.webkit.messageHandlers.reed.postMessage(payload); }
        window.reedSeek = function(){ throw new Error("Player not ready"); };
        window.reedCue = function(){};
        var tag = document.createElement('script');
        tag.src = "https://www.youtube.com/iframe_api";
        tag.onerror = function(){ post({kind:"failed", code:"api"}); };
        document.head.appendChild(tag);
        var player;
        function onYouTubeIframeAPIReady(){
          player = new YT.Player('player', {
            events: {
              onReady: function(){
                var seek;
                window.reedSeek = function(seconds, id){
                  player.seekTo(seconds, true);
                  seek = {seconds, id, deadline: Date.now() + 10000};
                };
                window.reedCue = function(seconds){ player.cueVideoById({videoId: "\(videoID)", startSeconds: seconds}); };
                post({kind:"ready"});
                var last = -1;
                setInterval(function(){
                  var seconds = player.getCurrentTime();
                  if (seek) {
                    var reached = Math.abs(seconds - seek.seconds) < 1;
                    if (!reached && Date.now() < seek.deadline) return;
                    post({kind:"seek", id:seek.id, reached});
                    seek = null;
                  }
                  if (seconds === last) return;
                  last = seconds;
                  post({kind:"time", seconds: seconds});
                }, 500);
              },
              onStateChange: function(event){ if (event.data === YT.PlayerState.PAUSED) post({kind:"paused"}); },
              onError: function(event){ post({kind:"failed", code: String(event.data)}); }
            }
          });
        }
        </script></body></html>
        """
    }
}

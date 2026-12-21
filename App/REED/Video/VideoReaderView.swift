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
    @State private var stageHeight: CGFloat = 0
    @State private var containerSize: CGSize = .zero
    @State private var cueNote: (target: AnnotationTarget, draft: String)?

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
        let isSideBySide = containerSize.width > containerSize.height
        let showsCaptions = hasCaptions && video.state.showsCaptions

        Group {
            if isSideBySide {
                HStack(spacing: 0) {
                    stage
                        .padding(REEDSpacing.gutter)
                        .frame(
                            width: showsCaptions ? containerSize.width * 0.58 : containerSize.width,
                            height: containerSize.height
                        )
                    if showsCaptions {
                        captions
                            .frame(width: containerSize.width * 0.42, height: containerSize.height)
                            .transition(.opacity)
                    }
                }
            } else {
                ZStack(alignment: showsCaptions ? .top : .center) {
                    if showsCaptions {
                        captions
                            .contentMargins(.top, stageHeight + REEDSpacing.gap, for: .scrollContent)
                            .contentMargins(.top, stageHeight, for: .scrollIndicators)
                            .transition(.opacity)
                    }
                    stage
                        .padding(.horizontal, REEDSpacing.gutter)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            stageHeight = $0
                        }
                }
                .frame(
                    maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: showsCaptions ? .top : .center
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            containerSize = $0
        }
        .animation(.smooth, value: showsCaptions)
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
        .alert(
            "Note",
            isPresented: Binding(
                get: { cueNote != nil },
                set: { _ in cueNote = nil }
            ),
            presenting: cueNote?.target
        ) { target in
            TextField("Note", text: Binding(
                get: { cueNote?.draft ?? "" },
                set: { cueNote?.draft = $0 }
            ))
            Button("Cancel", role: .cancel) {
                cueNote = nil
            }
            Button("Save") {
                if let draft = cueNote?.draft {
                    Task { await library.apply(.note(draft, target)) }
                }
            }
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

    private var stage: some View {
        player
            .aspectRatio(16 / 9, contentMode: .fit)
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
                }
            )
            .aspectRatio(16 / 9, contentMode: .fit)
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
                        .aspectRatio(16 / 9, contentMode: .fit)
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
                        }
                    )
                    .aspectRatio(16 / 9, contentMode: .fit)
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
                return .failed("Connect the server in Settings to play here")
            }
            return video.state.embed
        case .stream:
            return .ready
        case .unavailable:
            return .failed("This video has no playable source")
        }
    }

    private var captions: some View {
        let activeCueIndex = video.state.activeIndex
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(video.cues) { cue in
                    let cueState: CueRow.State = cue.index < activeCueIndex
                        ? .past
                        : cue.index == activeCueIndex ? .current : .ahead
                    Button {
                        video.send(.jumped(toCue: cue.index))
                    } label: {
                        CueRow(cue: cue, state: cueState)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        let itemID = package.material.id
                        let note = library.queries.annotations(for: itemID)[cue.index]?.first?.note ?? ""
                        Button(note.isEmpty ? "Add Note" : "Edit Note", systemImage: "square.and.pencil") {
                            cueNote = (cue.target(in: itemID), note)
                        }
                        Button("Copy", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = cue.text
                        }
                        Button("Copy Link to Moment", systemImage: "link") {
                            UIPasteboard.general.url = cue.link(in: itemID)
                        }
                    }
                    .id(cue.id)
                }
            }
            .backgroundPreferenceValue(CurrentCueBounds.self) { currentCueAnchor in
                GeometryReader { proxy in
                    if let currentCueAnchor {
                        let cueFrame = proxy[currentCueAnchor]
                        Color.clear
                            .reedSurface(.plate(cornerRadius: REEDRadius.concentric(REEDRadius.plate, inset: 8)))
                            .frame(width: cueFrame.width, height: cueFrame.height)
                            .offset(x: cueFrame.minX, y: cueFrame.minY)
                            .transition(.opacity)
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, REEDSpacing.gutter)
            .padding(.vertical, REEDSpacing.gap)
        }
        .scrollPosition(id: video.binding(\.pinnedCue, send: VideoAction.pinned), anchor: .center)
        .onScrollPhaseChange { _, phase in
            if phase == .interacting {
                video.send(.scrolledByHand)
            }
        }
    }
}

private struct CueRow: View {
    enum State {
        case past
        case current
        case ahead
    }

    let cue: VideoCue
    let state: State
    @AppStorage(ReaderAppearance.fontKey) private var readerFont = ReaderFont.system

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(Duration.seconds(cue.startSeconds).formatted(.time(pattern: cue.startSeconds >= 3600 ? .hourMinuteSecond : .minuteSecond)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(state == .current ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(minWidth: 36, alignment: .trailing)
            Text(cue.text)
                .font(readerFont.font(.body))
                .foregroundStyle(state == .past ? .secondary : .primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .anchorPreference(key: CurrentCueBounds.self, value: .bounds) { state == .current ? $0 : nil }
        .contentShape(.rect)
    }
}

private struct CurrentCueBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct VideoPlaceholder<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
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
        controller.allowsPictureInPicturePlayback = true
        context.coordinator.observe(player, seconds: onSeconds, paused: onPause)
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

    final class Coordinator {
        var lastDispatchedSeekID: Int?
        private var timeObserver: Any?
        private var statusObserver: NSKeyValueObservation?

        func observe(
            _ player: AVPlayer,
            seconds: @escaping @MainActor (Double) -> Void,
            paused: @escaping @MainActor () -> Void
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
        }

        func stop(_ player: AVPlayer?) {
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

    static func page(videoID: String, origin: URL, start: Double, generation: Int) -> String {
        let startAt = max(0, Int(start.rounded(.down)))
        let host = origin.scheme.map { "\($0)://\(origin.host() ?? "")" } ?? origin.absoluteString
        return """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;background:#000;height:100%}iframe{position:absolute;inset:0;width:100%;height:100%;border:0}</style>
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

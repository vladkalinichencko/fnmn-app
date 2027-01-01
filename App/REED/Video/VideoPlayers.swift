import AVKit
import CorePrimitives
import REEDCore
import SwiftUI
import WebKit

struct SystemPlayer: UIViewControllerRepresentable {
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
        private var generation = EpochFence()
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
        guard let data = await YouTubeOEmbedClient.fetchData(videoID: videoID) else {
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

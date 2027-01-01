import AVKit
import CorePrimitives
import REEDCore
import SwiftUI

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
              let player = controller.player else {
            return
        }
        context.coordinator.seek(
            seek,
            in: player,
            onDone: onSeekDone,
            onFailed: onSeekFailed
        )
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
        private let aspectRatioJob = LatestTask()

        func seek(
            _ seek: VideoSeek,
            in player: AVPlayer,
            onDone: @escaping @MainActor (Int) -> Void,
            onFailed: @escaping @MainActor (Int, String) -> Void
        ) {
            guard lastDispatchedSeekID != seek.id else {
                return
            }
            lastDispatchedSeekID = seek.id
            let seekID = seek.id
            player.seek(
                to: CMTime(seconds: seek.seconds, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            ) { finished in
                Task { @MainActor in
                    if finished {
                        onDone(seekID)
                    } else {
                        onFailed(seekID, "Player interrupted the seek.")
                    }
                }
            }
        }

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
            aspectRatioJob.replace {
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
            aspectRatioJob.cancel()
            presentationSizeObserver = nil
            if let timeObserver {
                player?.removeTimeObserver(timeObserver)
            }
            statusObserver = nil
            player?.pause()
        }
    }
}

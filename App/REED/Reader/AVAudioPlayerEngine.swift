import AVFoundation
import Foundation

@MainActor
protocol NarrationAudioEngine: AnyObject {
    var onFinish: ((Bool) -> Void)? {
        get set
    }
    var currentTime: TimeInterval {
        get
    }
    var duration: TimeInterval {
        get
    }
    var isPlaying: Bool {
        get
    }
    func prepare(audioData: Data) throws
    func play(at time: TimeInterval, rate: Float)
    func pause()
    func seek(to time: TimeInterval)
    func setRate(_ rate: Float)
    func stop()
}

@MainActor
final class AVAudioPlayerEngine: NSObject, NarrationAudioEngine, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    var onFinish: ((Bool) -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if player === self.player {
            onFinish?(flag)
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }

    var currentTime: TimeInterval {
        player?.currentTime ?? 0
    }

    var duration: TimeInterval {
        player?.duration ?? 0
    }

    var isPlaying: Bool {
        player?.isPlaying ?? false
    }

    func prepare(audioData: Data) throws {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        let audioPlayer = try AVAudioPlayer(data: audioData)
        audioPlayer.delegate = self
        audioPlayer.enableRate = true
        audioPlayer.prepareToPlay()
        player = audioPlayer
    }

    func play(at time: TimeInterval, rate: Float) {
        guard let player else {
            return
        }
        player.currentTime = min(max(time, 0), player.duration)
        player.rate = rate
        if !player.play() {
            onFinish?(false)
        }
    }

    func pause() {
        player?.pause()
    }

    func seek(to time: TimeInterval) {
        guard let player else {
            return
        }
        player.currentTime = min(max(time, 0), player.duration)
    }

    func setRate(_ rate: Float) {
        player?.rate = rate
    }

    func stop() {
        player?.stop()
        player = nil
    }
}

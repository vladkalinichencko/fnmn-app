import REEDCore
import SwiftUI

struct AudioNarrationBar: View {
    let player: AudioNarrationPlayer
    @State private var copiedErrorDetails = false

    var body: some View {
        Group {
            switch player.phase {
            case .idle:
                EmptyView()
            case let .preparing(stage, done, total, _):
                preparingContent(stage: stage, done: done, total: total)
            case .downloading:
                downloadingContent
            case let .playing(_, currentTime, duration, rate):
                playbackContent(isPlaying: true, currentTime: currentTime, duration: duration, rate: rate)
            case let .paused(_, currentTime, duration, rate):
                playbackContent(isPlaying: false, currentTime: currentTime, duration: duration, rate: rate)
            case let .failed(issue):
                failedContent(issue: issue)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, Tokens.gutter)
        .padding(.vertical, 8)
        .onChange(of: player.phase) {
            copiedErrorDetails = false
        }
    }

    private func preparingContent(stage: String, done: Int?, total: Int?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .foregroundStyle(Tokens.accent)
                Text(stage)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if done == nil || total == nil {
                    ProgressView()
                        .progressViewStyle(GraySpinner())
                }
                closeButton
            }

            if let done, let total, total > 0 {
                ProgressView(value: Double(done), total: Double(total))
                    .tint(Tokens.accent)
            }
        }
    }

    private var downloadingContent: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(Tokens.accent)
            Text("Downloading audio…")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            ProgressView()
                .progressViewStyle(GraySpinner())
            closeButton
        }
    }

    private func playbackContent(
        isPlaying: Bool,
        currentTime: Double,
        duration: Double,
        rate: Float
    ) -> some View {
        let clampedDuration = max(duration, 0)
        let clampedCurrent = min(max(currentTime, 0), clampedDuration)
        let progress = clampedDuration > 0 ? clampedCurrent / clampedDuration : 0

        return VStack(spacing: 8) {
            VStack(spacing: 4) {
                ProgressView(value: progress, total: 1)
                    .tint(Tokens.accent)
                HStack {
                    Text(Self.formatTimestamp(clampedCurrent))
                    Spacer()
                    Text("-\(Self.formatTimestamp(max(clampedDuration - clampedCurrent, 0)))")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Menu {
                    ForEach(NarrationState.supportedRates, id: \.self) { option in
                        Button {
                            player.setRate(option)
                        } label: {
                            if abs(option - rate) < 0.01 {
                                Label(Self.formatRate(option), systemImage: "checkmark")
                            } else {
                                Text(Self.formatRate(option))
                            }
                        }
                    }
                } label: {
                    Text(Self.formatRate(rate))
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .frame(minWidth: 42, minHeight: 32)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                Button("Previous Block", systemImage: "backward.end.fill") {
                    player.previousBlock()
                }
                .labelStyle(.iconOnly)
                .frame(width: 32, height: 36)

                Button("Back 15 Seconds", systemImage: "gobackward.15") {
                    player.skip(by: -15)
                }
                .labelStyle(.iconOnly)
                .frame(width: 34, height: 36)

                Button(
                    isPlaying ? "Pause" : "Play",
                    systemImage: isPlaying ? "pause.fill" : "play.fill"
                ) {
                    player.togglePlayPause()
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Tokens.accent, in: .circle)

                Button("Forward 15 Seconds", systemImage: "goforward.15") {
                    player.skip(by: 15)
                }
                .labelStyle(.iconOnly)
                .frame(width: 34, height: 36)

                Button("Next Block", systemImage: "forward.end.fill") {
                    player.nextBlock()
                }
                .labelStyle(.iconOnly)
                .frame(width: 32, height: 36)

                Spacer(minLength: 4)

                closeButton
            }
            .buttonStyle(.plain)
        }
    }

    private func failedContent(issue: UserFacingIssue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(issue.summary)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                closeButton
            }

            HStack(spacing: 10) {
                Button("Retry", systemImage: "arrow.clockwise") {
                    player.retry()
                }
                .buttonStyle(.borderedProminent)
                .tint(Tokens.accent)
                .controlSize(.small)

                Button(
                    copiedErrorDetails ? "Copied" : "Copy Error Details",
                    systemImage: copiedErrorDetails ? "checkmark" : "doc.on.doc"
                ) {
                    UIPasteboard.general.string = issue.developerReport
                    copiedErrorDetails = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var closeButton: some View {
        Button("Close Audio Narration", systemImage: "xmark") {
            player.stop()
        }
        .labelStyle(.iconOnly)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
        .frame(width: 32, height: 32)
        .buttonStyle(.plain)
    }

    private static func formatRate(_ rate: Float) -> String {
        if abs(rate - Float(Int(rate))) < 0.01 {
            return "\(Int(rate)).0x"
        }
        if abs(rate * 10 - (rate * 10).rounded()) < 0.01 {
            return String(format: "%.1fx", rate)
        }
        return String(format: "%.2fx", rate)
    }

    private static func formatTimestamp(_ seconds: Double) -> String {
        let totalSeconds = max(Int(seconds.rounded(.down)), 0)
        let minutes = totalSeconds / 60
        let remainingSeconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, remainingSeconds)
    }
}

import REEDCore
import REEDDesignSystem
import SwiftUI

struct AudioNarrationBar: View {
    let player: AudioNarrationPlayer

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
        .reedSurface(.floatingBar())
    }

    private func preparingContent(stage: String, done: Int?, total: Int?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .foregroundStyle(REEDColor.accent)
                Text(stage)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if done == nil || total == nil {
                    ProgressView()
                        .progressViewStyle(REEDGraySpinner())
                }
                closeButton
            }

            if let done, let total, total > 0 {
                ProgressView(value: Double(done), total: Double(total))
                    .tint(REEDColor.accent)
            }
        }
    }

    private var downloadingContent: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(REEDColor.accent)
            Text("Downloading audio…")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            ProgressView()
                .progressViewStyle(REEDGraySpinner())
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

        return VStack(spacing: REEDSpacing.sm) {
            VStack(spacing: REEDSpacing.xs) {
                REEDProgressLine(progress: progress)
                HStack {
                    Text(Self.formatTimestamp(clampedCurrent))
                    Spacer()
                    Text("-\(Self.formatTimestamp(max(clampedDuration - clampedCurrent, 0)))")
                }
                .font(REEDTypography.timestamp)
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

                REEDIconButton("Previous Block", systemImage: "backward.end.fill", size: .regular, variant: .plain) {
                    player.previousBlock()
                }

                REEDIconButton("Back 15 Seconds", systemImage: "gobackward.15", size: .regular, variant: .plain) {
                    player.skip(by: -15)
                }

                REEDIconButton(
                    isPlaying ? "Pause" : "Play",
                    systemImage: isPlaying ? "pause.fill" : "play.fill",
                    size: .prominent,
                    variant: .solidAccent
                ) {
                    player.togglePlayPause()
                }

                REEDIconButton("Forward 15 Seconds", systemImage: "goforward.15", size: .regular, variant: .plain) {
                    player.skip(by: 15)
                }

                REEDIconButton("Next Block", systemImage: "forward.end.fill", size: .regular, variant: .plain) {
                    player.nextBlock()
                }

                Spacer(minLength: 4)

                closeButton
            }
            .buttonStyle(.plain)
        }
    }

    private func failedContent(issue: UserFacingIssue) -> some View {
        HStack(spacing: 10) {
            Text(issue.summary)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(REEDColor.metaText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            REEDIconButton("Retry", systemImage: "arrow.clockwise", size: .control, variant: .solidAccent) {
                player.retry()
            }

            closeButton
        }
        .contextMenu {
            Button("Retry", systemImage: "arrow.clockwise") {
                player.retry()
            }
            Button("Copy Error Details", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = issue.developerReport
            }
            Button("Close", systemImage: "xmark") {
                player.stop()
            }
        }
    }

    private var closeButton: some View {
        REEDIconButton("Close Audio Narration", systemImage: "xmark", size: .control, variant: .plain) {
            player.stop()
        }
        .foregroundStyle(.secondary)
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

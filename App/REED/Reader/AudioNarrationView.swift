import REEDCore
import REEDDesignSystem
import SwiftUI

struct AudioNarrationBar: View {
    let player: AudioNarrationPlayer
    @State private var scrubFraction: Double?
    @State private var showsSpeedPicker = false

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
        .animation(REEDMotion.snappy, value: showsSpeedPicker)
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
                if done == nil || (total ?? 0) <= 0 {
                    ProgressView()
                        .progressViewStyle(REEDGraySpinner())
                }
                closeButton
            }

            if let done, let total, total > 0 {
                REEDProgressLine(progress: Double(done) / Double(total))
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
        let liveProgress = clampedDuration > 0 ? clampedCurrent / clampedDuration : 0
        let displayedProgress = scrubFraction ?? liveProgress
        let displayedTime = scrubFraction.map { $0 * clampedDuration } ?? clampedCurrent

        return VStack(spacing: REEDSpacing.sm) {
            VStack(spacing: REEDSpacing.xs) {
                scrubTrack(progress: displayedProgress, duration: clampedDuration)
                HStack {
                    Text(Self.formatTimestamp(displayedTime))
                    Spacer()
                    Text("-\(Self.formatTimestamp(max(clampedDuration - displayedTime, 0)))")
                }
                .font(REEDTypography.timestamp)
                .foregroundStyle(.secondary)
            }

            if showsSpeedPicker {
                speedPickerRow(activeRate: rate)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack(spacing: 12) {
                Button {
                    showsSpeedPicker.toggle()
                } label: {
                    Text(Self.formatRate(rate))
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(showsSpeedPicker ? REEDColor.onAccent : .primary)
                        .padding(.horizontal, REEDSpacing.sm)
                        .frame(minWidth: 46, minHeight: 30)
                        .background {
                            if showsSpeedPicker {
                                Capsule()
                                    .fill(REEDColor.accent)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Playback Speed \(Self.formatRate(rate))")

                Spacer(minLength: 4)

                REEDIconButton("Previous Block", systemImage: "backward.end.fill", size: .regular, variant: .plain) {
                    player.previousBlock()
                }

                REEDIconButton("Back 10 Seconds", systemImage: "gobackward.10", size: .regular, variant: .plain) {
                    player.skip(by: -NarrationState.skipInterval)
                }

                REEDIconButton(
                    isPlaying ? "Pause" : "Play",
                    systemImage: isPlaying ? "pause.fill" : "play.fill",
                    size: .prominent,
                    variant: .solidAccent
                ) {
                    player.togglePlayPause()
                }

                REEDIconButton("Forward 10 Seconds", systemImage: "goforward.10", size: .regular, variant: .plain) {
                    player.skip(by: NarrationState.skipInterval)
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

    private func scrubTrack(progress: Double, duration: Double) -> some View {
        REEDProgressLine(progress: progress)
            .padding(.vertical, REEDSpacing.xs)
            .contentShape(.rect)
            .overlay {
                GeometryReader { geometry in
                    Color.clear
                        .contentShape(.rect)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    guard duration > 0, geometry.size.width > 0 else {
                                        return
                                    }
                                    scrubFraction = min(max(Double(value.location.x / geometry.size.width), 0), 1)
                                }
                                .onEnded { value in
                                    guard duration > 0, geometry.size.width > 0 else {
                                        scrubFraction = nil
                                        return
                                    }
                                    let fraction = min(max(Double(value.location.x / geometry.size.width), 0), 1)
                                    scrubFraction = nil
                                    player.seek(to: fraction * duration)
                                }
                        )
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Narration Progress")
            .accessibilityValue("\(Int((min(max(progress, 0), 1) * 100).rounded())) percent")
    }

    private func speedPickerRow(activeRate: Float) -> some View {
        HStack(spacing: REEDSpacing.xs) {
            ForEach(NarrationState.supportedRates, id: \.self) { option in
                let isSelected = abs(option - activeRate) < 0.01
                Button {
                    player.setRate(option)
                    showsSpeedPicker = false
                } label: {
                    Text(Self.formatRate(option))
                        .font(.footnote.weight(isSelected ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? REEDColor.onAccent : .primary)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(REEDColor.accent)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(REEDSpacing.xxs)
        .background {
            Capsule()
                .fill(REEDColor.hoverFill)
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
        REEDIconButton(
            "Close Audio Narration",
            systemImage: "xmark",
            size: .control,
            variant: .plainSecondary
        ) {
            player.stop()
        }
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

import CorePrimitives
import REEDCore
import REEDDesignSystem
import SwiftUI
import Textual

extension AnnotationCommand {
    var title: String {
        switch self {
        case .mark(.highlight): "Highlight"
        case .unmark(.highlight): "Remove Highlight"
        case .mark(.strikethrough): "Strikethrough"
        case .unmark(.strikethrough): "Remove Strikethrough"
        }
    }

    var systemImage: String {
        switch self {
        case .mark(.highlight), .unmark(.highlight): "highlighter"
        case .mark(.strikethrough), .unmark(.strikethrough): "strikethrough"
        }
    }
}

struct NextPullState: Equatable {
    static let showThreshold: CGFloat = 0.1
    static let revealDistance: CGFloat = 24
    static let armThreshold: CGFloat = 72
    static let unarmThreshold: CGFloat = 56

    enum Phase: Equatable {
        case idle
        case pulling(progress: CGFloat)
        case armed
        case triggered
    }

    private(set) var phase: Phase = .idle

    var progress: CGFloat {
        switch phase {
        case .idle:
            0
        case let .pulling(value):
            value
        case .armed, .triggered:
            1
        }
    }

    var isArmed: Bool {
        phase == .armed
    }

    var isVisible: Bool {
        switch phase {
        case .idle, .triggered:
            false
        case .pulling, .armed:
            true
        }
    }

    @discardableResult
    mutating func update(overscroll: CGFloat, isInteracting: Bool) -> Bool {
        let clampedOverscroll = max(overscroll, 0)

        switch phase {
        case .triggered:
            return false

        case .armed:
            if !isInteracting {
                phase = .triggered
                return true
            }
            if clampedOverscroll < Self.unarmThreshold {
                if clampedOverscroll > Self.showThreshold {
                    phase = .pulling(progress: min(clampedOverscroll / Self.armThreshold, 1))
                } else {
                    phase = .idle
                }
            }
            return false

        case .idle, .pulling:
            guard isInteracting else {
                phase = .idle
                return false
            }
            if clampedOverscroll >= Self.armThreshold {
                phase = .armed
            } else if clampedOverscroll > Self.showThreshold {
                phase = .pulling(progress: min(clampedOverscroll / Self.armThreshold, 1))
            } else {
                phase = .idle
            }
            return false
        }
    }

    @discardableResult
    mutating func triggerManually() -> Bool {
        guard phase != .triggered else {
            return false
        }
        phase = .triggered
        return true
    }

    mutating func reset() {
        phase = .idle
    }
}

struct ReadingArticleHeader: View {
    let reader: ReaderCoordinator
    let document: ReaderDocument

    var body: some View {
        if let leadIndex = document.lead,
           case let .image(_, imagePath) = document.blocks[leadIndex] {
            let coverImageURL = reader.baseURL.appending(path: imagePath)
            LeadImage(url: coverImageURL)
                .opensMedia(coverImageURL)
                .padding(.bottom, REEDSpacing.gap)
        }

        MaterialHeader(title: reader.title, source: reader.source)
            .padding(.bottom, 2 * REEDSpacing.gap)
    }
}

struct ReturnToReadingButton: View {
    let reader: ReaderCoordinator
    let returnTarget: ReturnTarget?

    var body: some View {
        if let returnTarget {
            Button {
                if reader.isNarrationActive, reader.narrationScrollMode == .detached {
                    reader.resumeNarrationAutoScroll()
                } else if reader.state.showsLine,
                          let activeLine = reader.state.line,
                          reader.y(of: activeLine) != nil {
                    reader.scrollToReadingLine(activeLine)
                } else {
                    withAnimation(.smooth(duration: 0.3)) {
                        reader.scroll(returnTarget.piece, REEDMetrics.readingAnchor)
                    }
                }
            } label: {
                Image(
                    systemName: returnTarget.direction == .up
                        ? "chevron.up"
                        : "chevron.down"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .glassEffect(.regular, in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Return to Reading Place")
            .padding(.trailing, REEDSpacing.gutter)
            .padding(.bottom, REEDSpacing.gutter)
            .transition(.scale(scale: 0.85).combined(with: .opacity))
        }
    }
}

struct NextArticleBubble: View {
    let canAdvance: Bool
    let isAdvancing: Bool
    let isConfirmingComplete: Bool
    let bottomOverscroll: CGFloat
    let nextPull: NextPullState
    let nextItem: LibraryItem?
    let onTrigger: () -> Void

    var body: some View {
        let isShown = (isConfirmingComplete || (canAdvance && bottomOverscroll > NextPullState.showThreshold)) && !isAdvancing
        let activePull = isConfirmingComplete ? max(bottomOverscroll, NextPullState.armThreshold) : bottomOverscroll
        let reveal = isConfirmingComplete ? 1 : min(max(activePull / NextPullState.revealDistance, 0), 1)
        let armProgress = isConfirmingComplete ? 1 : min(max(activePull / NextPullState.armThreshold, 0), 1)
        let isArmed = nextPull.isArmed || isConfirmingComplete
        let travelPull = max(activePull - NextPullState.revealDistance, 0)
        let riseOffset = shouldRiseOffset(isShown: isShown, isAdvancing: isAdvancing, reveal: reveal, extraPull: travelPull)
        let pillOpacity = isShown ? Double(min(reveal * 2.2, 1)) : 0

        Button(action: onTrigger) {
            HStack(spacing: REEDSpacing.sm) {
                Image(systemName: isArmed ? "checkmark.circle.fill" : "arrow.up.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isArmed ? REEDColor.onAccent : .primary)
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .symbolEffect(.bounce.up, value: isArmed)
                Text(nextItem == nil ? "Mark Read" : "Mark Read & Next")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isArmed ? REEDColor.onAccent : .primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background {
                Capsule()
                    .fill(REEDColor.accent)
                    .opacity(isArmed ? 1 : 0)
            }
            .glassEffect(
                isArmed ? .regular.tint(REEDColor.accent) : .regular,
                in: .capsule
            )
            .animation(REEDMotion.snappy, value: isArmed)
        }
        .buttonStyle(.plain)
        .scaleEffect(isConfirmingComplete ? 1.06 : (0.94 + 0.06 * armProgress + (isArmed ? 0.04 : 0)))
        .opacity(pillOpacity)
        .offset(y: riseOffset)
        .padding(.bottom, REEDSpacing.gutter)
        .allowsHitTesting(isShown)
        .animation(REEDMotion.snappy, value: isConfirmingComplete)
        .animation(REEDMotion.smooth, value: isAdvancing)
    }

    private func shouldRiseOffset(isShown: Bool, isAdvancing: Bool, reveal: CGFloat, extraPull: CGFloat) -> CGFloat {
        if isAdvancing {
            return 28
        }
        if !isShown {
            return 76
        }
        return (1 - reveal) * 68 - extraPull * 0.25
    }
}

struct ReadingRowReveal: ViewModifier {
    @State private var isRevealed: Bool

    init(isNew: Bool) {
        _isRevealed = State(initialValue: !isNew)
    }

    func body(content: Content) -> some View {
        content
            .visualEffect { [isRevealed] visualContent, _ in
                visualContent
                    .offset(y: isRevealed ? 0 : -10)
                    .opacity(isRevealed ? 1 : 0)
                    .blur(radius: isRevealed ? 0 : 5)
            }
            .onAppear {
                guard !isRevealed else {
                    return
                }
                withAnimation(.spring(duration: 0.32, bounce: 0.22)) {
                    isRevealed = true
                }
            }
    }
}

struct TextLinesListModifier: ViewModifier {
    let isActive: Bool
    let onChange: ([ClosedRange<CGFloat>]) -> Void

    func body(content: Content) -> some View {
        content.textual.onTextLinesChange(isActive: isActive) { lines in
            onChange(lines)
        }
    }
}

extension ReadingSession {
    func articleRow(
        pieceIndex: Int,
        document: ReaderDocument,
        readShare: Double,
        markedReadThroughPiece: Int?,
        annotationsByPiece: [Int: [Annotation]],
        findsByPiece: [Int: [TextSpan]],
        activeFind: TextMatch?
    ) -> some View {
        BlockView(
            block: document.blocks[pieceIndex],
            index: pieceIndex,
            baseURL: reader.baseURL,
            isNoting: reader.state.mode == .noting(pieceIndex),
            readShare: readShare,
            markedReadThrough: markedReadThroughPiece == pieceIndex,
            annotations: annotationsByPiece[pieceIndex] ?? [],
            fold: fold(of: pieceIndex, in: document, folded: reader.state.folded),
            finds: findsByPiece[pieceIndex] ?? [],
            activeFind: activeFind?.piece == pieceIndex ? activeFind?.span : nil,
            narration: narrationAppearance(for: pieceIndex),
            allowsNarrationTap: narratedPiece != nil && !tapAdvancesLine
        )
        .equatable()
        .padding(.bottom, REEDSpacing.gap)
        .reedRowFrame(active: reader.tracksLineLayout, in: Self.column) { frame in
            reader.rowChanged(pieceIndex, frame)
        }
        .modifier(ReadingRowReveal(isNew: reader.revealed.contains(pieceIndex)))
    }

    func narrationAppearance(for pieceIndex: Int) -> NarrationBlockAppearance {
        guard let narratedPiece else {
            return .none
        }
        if pieceIndex < narratedPiece {
            return .spoken
        }
        if pieceIndex == narratedPiece {
            return .active(cursor: narrationCursor, segment: narrationSegment)
        }
        return .upcoming
    }
}

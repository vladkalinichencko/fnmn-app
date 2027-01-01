import CorePrimitives
import REEDCore
import REEDDesignSystem
import SwiftUI

struct SpeedReaderMenuControls: View {
    let player: SpeedPlayer
    @AppStorage(ReaderAppearance.speedKey) private var wordsPerMinute = 250
    @AppStorage(ReaderAppearance.speedWordsKey) private var wordsPerFrameSetting = 1
    @AppStorage(ReaderAppearance.speedOrientationKey) private var orientationRaw = SpeedOrientation.horizontal.rawValue

    private static let controlStep = 25

    private var orientation: SpeedOrientation {
        get {
            SpeedOrientation(rawValue: orientationRaw) ?? .horizontal
        }
        nonmutating set {
            orientationRaw = newValue.rawValue
        }
    }

    private var orientationBinding: Binding<SpeedOrientation> {
        Binding(
            get: { orientation },
            set: { updated in
                orientation = updated
                player.orientation = updated
            }
        )
    }

    private var wordsPerFrameBinding: Binding<Int> {
        Binding(
            get: { wordsPerFrameSetting >= 2 ? 2 : 1 },
            set: { updated in
                wordsPerFrameSetting = updated
                player.wordsPerFrame = updated
            }
        )
    }

    var body: some View {
        Picker("Layout", selection: orientationBinding) {
            Label("Horizontal", systemImage: "arrow.left.and.right")
                .tag(SpeedOrientation.horizontal)
            Label("Vertical", systemImage: "arrow.up.and.down")
                .tag(SpeedOrientation.vertical)
        }
        .pickerStyle(.palette)
        Picker("Words", selection: wordsPerFrameBinding) {
            Label("1 word", systemImage: "1.square").tag(1)
            Label("2 words", systemImage: "2.square").tag(2)
        }
        .pickerStyle(.palette)
        Section {
            Text("\(wordsPerMinute) wpm")
            ControlGroup {
                Button("Slower", systemImage: "minus") {
                    persistSpeed(wordsPerMinute - Self.controlStep)
                }
                .disabled(wordsPerMinute <= SpeedPress.speedRange.lowerBound)
                Button("Faster", systemImage: "plus") {
                    persistSpeed(wordsPerMinute + Self.controlStep)
                }
                .disabled(wordsPerMinute >= SpeedPress.speedRange.upperBound)
            }
            .menuActionDismissBehavior(.disabled)
        }
    }

    private func persistSpeed(_ updatedSpeed: Int) {
        let clamped = SpeedPress.clampSpeed(updatedSpeed)
        player.wordsPerMinute = clamped
        if wordsPerMinute != clamped {
            wordsPerMinute = clamped
        }
    }
}

struct SpeedReader: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    let reader: ReaderCoordinator
    let player: SpeedPlayer
    let start: ReadingLine
    @State private var press = SpeedPress()
    @State private var holdJob = LatestTask()
    @State private var bubbleDecayJob = LatestTask()
    @State private var bubbleAnchor = CGPoint.zero
    @State private var bubbleStretch: CGFloat = 0
    @State private var ribbonPosition = 0.0
    @State private var lastDragSample: (location: CGPoint, time: Date)?
    @State private var lastSavedLine: ReadingLine?
    @State private var stageSize = CGSize.zero
    @AppStorage(ReaderAppearance.speedKey) private var wordsPerMinute = 250
    @AppStorage(ReaderAppearance.speedWordsKey) private var wordsPerFrameSetting = 1
    @AppStorage(ReaderAppearance.speedOrientationKey) private var orientationRaw = SpeedOrientation.horizontal.rawValue
    @AppStorage(ReaderAppearance.fontKey) private var font = ReaderFont.system
    @AppStorage(ReaderAppearance.typeSizeKey) private var typeSize = ReaderAppearance.defaultSize
    @AppStorage(ReaderAppearance.backgroundKey) private var background = ReaderBackground.plain

    init(reader: ReaderCoordinator, player: SpeedPlayer, start: ReadingLine) {
        self.reader = reader
        self.player = player
        self.start = start
    }

    private static let twoWordFontScale: CGFloat = 0.78
    private static let builtInPauses = SpeedPauseProfile(.regular)

    private var orientation: SpeedOrientation {
        get {
            SpeedOrientation(rawValue: orientationRaw) ?? .horizontal
        }
        nonmutating set {
            orientationRaw = newValue.rawValue
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            chapterProgressBar
                .padding(.horizontal, REEDSpacing.gutter)
                .padding(.bottom, REEDSpacing.xs)
        }
        .reedCanvasBackground(background.canvas)
        .task {
            #if DEBUG && targetEnvironment(simulator)
            let qaRoute = ProcessInfo.processInfo.environment["REED_UI_QA_ROUTE"] ?? ""
            if qaRoute == "reader-speed-v" {
                orientation = .vertical
                wordsPerFrameSetting = 1
            } else if qaRoute == "reader-speed-v2" {
                orientation = .vertical
                wordsPerFrameSetting = 2
            } else if qaRoute == "reader-speed-h2" {
                orientation = .horizontal
                wordsPerFrameSetting = 2
            } else if qaRoute == "reader-speed-h" || qaRoute == "reader-speed-bubble" {
                orientation = .horizontal
                wordsPerFrameSetting = 1
            }
            #endif
            let initialLine = reader.state.showsLine ? (reader.state.line ?? start) : start
            player.wordsPerMinute = wordsPerMinute
            player.wordsPerFrame = wordsPerFrameSetting >= 2 ? 2 : 1
            player.orientation = orientation
            player.pauseProfile = Self.builtInPauses
            await player.load(reader.document, from: initialLine)
            snapRibbonPosition()
        }
        .onChange(of: wordsPerMinute) {
            player.wordsPerMinute = wordsPerMinute
        }
        .onChange(of: wordsPerFrameSetting) {
            player.wordsPerFrame = wordsPerFrameSetting >= 2 ? 2 : 1
            snapRibbonPosition()
        }
        .onChange(of: orientationRaw) {
            player.orientation = orientation
            snapRibbonPosition()
        }
        .onChange(of: player.activeRowIndex) {
            guard !press.isScrubbing else {
                return
            }
            let target = Double(player.activeRowIndex)
            if player.isPlaying || abs(target - ribbonPosition) > 5 {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    ribbonPosition = target
                }
            } else {
                withAnimation(REEDMotion.snappy) {
                    ribbonPosition = target
                }
            }
        }
        .onChange(of: player.mode) { _, nextMode in
            if nextMode == .ended {
                saveShown()
            }
        }
        .onChange(of: press.isScrubbing) { wasScrubbing, isScrubbing in
            if wasScrubbing && !isScrubbing && !player.isCoasting {
                saveShown()
            }
        }
        .onChange(of: player.isCoasting) { wasCoasting, isCoasting in
            if wasCoasting && !isCoasting {
                saveShown()
            }
        }
        .onChange(of: scenePhase) {
            guard scenePhase != .active else {
                return
            }
            apply(press.cancel())
            persistSpeed(player.wordsPerMinute)
            saveShown()
            if scenePhase == .background {
                recordSummary()
            }
        }
        .onDisappear {
            apply(press.cancel())
            persistSpeed(player.wordsPerMinute)
            saveShown()
            recordSummary()
        }
    }

    @ViewBuilder
    private var chapterProgressBar: some View {
        let segments = currentChapterSegments
        if !segments.isEmpty {
            REEDSegmentedProgressLine(
                segments: segments.map { (weight: $0.weight, fill: $0.fill) }
            )
            .animation(REEDMotion.smooth, value: segments)
        } else {
            REEDProgressLine(progress: 0)
        }
    }

    private var currentChapterSegments: [SpeedText.ChapterSegment] {
        guard let activeToken = player.token else {
            return []
        }
        return SpeedText.chapterSegments(
            at: activeToken.block,
            share: activeToken.share,
            in: reader.document
        )
    }

    @ViewBuilder
    private var stage: some View {
        if player.text != nil {
            if !player.rows.isEmpty {
                ribbonStage(rows: player.rows)
            } else {
                Text("Nothing left to read.")
                    .foregroundStyle(.secondary)
            }
        } else {
            REEDLoadingView()
        }
    }

    private func ribbonStage(rows: [SpeedRow]) -> some View {
        let activeRow = rows.indices.contains(player.activeRowIndex)
            ? rows[player.activeRowIndex]
            : rows[0]
        let baseScale = ReaderAppearance.sizeScale(for: typeSize)
        let effectiveScale = wordsPerFrameSetting >= 2 ? baseScale * Self.twoWordFontScale : baseScale
        let wordFont = font.font(.largeTitle, scale: effectiveScale)
        let singleSpaceWidth = (" " as NSString).size(
            withAttributes: [.font: UIFont.systemFont(ofSize: 34 * effectiveScale, weight: .bold)]
        ).width
        let itemSpacing: CGFloat = orientation == .horizontal
            ? singleSpaceWidth
            : 10 * effectiveScale
        let fitWidth = max(stageSize.width - 2 * REEDSpacing.gutter, 120)
        #if DEBUG && targetEnvironment(simulator)
        let showsPreviewBubble = ProcessInfo.processInfo.environment["REED_UI_QA_ROUTE"] == "reader-speed-bubble"
        #else
        let showsPreviewBubble = false
        #endif
        let showsBubble = press.isHolding || showsPreviewBubble

        return ZStack {
            SpeedRibbonView(
                rows: rows,
                orientation: orientation,
                position: ribbonPosition,
                font: wordFont,
                itemSpacing: itemSpacing,
                maxWordWidth: fitWidth
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .mask(ribbonMask)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            stageSize = size
        }
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 0, height: 0)
                .overlay(alignment: .bottom) {
                    if showsBubble {
                        speedBubble()
                            .transition(
                                .scale(scale: 0.42, anchor: .bottom)
                                    .combined(with: .opacity)
                            )
                    }
                }
                .animation(SpeedPress.bubbleRevealAnimation, value: showsBubble)
                .offset(
                    x: showsPreviewBubble && bubbleAnchor == .zero ? stageSize.width * 0.5 : bubbleAnchor.x,
                    y: showsPreviewBubble && bubbleAnchor == .zero ? stageSize.height * 0.62 : bubbleAnchor.y
                )
                .allowsHitTesting(false)
        }
        .sensoryFeedback(.selection, trigger: player.scrubTick)
        .sensoryFeedback(.impact(weight: .heavy, intensity: 1.0), trigger: press.isHolding) { _, isHolding in
            isHolding
        }
        .gesture(stageGesture(rowCount: rows.count))
        .accessibilityElement()
        .accessibilityLabel(activeRow.text)
        .accessibilityHint("Hold to play, or activate to toggle playback")
        .accessibilityAction {
            player.toggle()
        }
    }

    @ViewBuilder
    private var ribbonMask: some View {
        switch orientation {
        case .horizontal:
            Rectangle()
        case .vertical:
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.14),
                    .init(color: .black, location: 0.86),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func speedBubble() -> some View {
        Text("\(wordsPerMinute)")
            .font(.title2.weight(.bold).monospacedDigit())
            .contentTransition(.numericText(value: Double(wordsPerMinute)))
            .fixedSize()
            .foregroundStyle(.primary)
            .padding(.horizontal, REEDSpacing.section)
            .padding(.vertical, REEDSpacing.md)
            .frame(minWidth: 96, minHeight: 70)
            .glassEffect(.regular, in: Capsule())
            .fixedSize()
            .scaleEffect(
                x: 1 + bubbleStretch,
                y: 1 - bubbleStretch * 0.65,
                anchor: .bottom
            )
            .animation(REEDMotion.snappy, value: wordsPerMinute)
            .allowsHitTesting(false)
    }

    private func stageGesture(rowCount: Int) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { dragValue in
                let now = Date.now
                var velocityX: CGFloat = 0
                if let previousSample = lastDragSample {
                    let elapsed = now.timeIntervalSince(previousSample.time)
                    if elapsed > 0.004 {
                        velocityX = (dragValue.location.x - previousSample.location.x) / CGFloat(elapsed)
                    }
                }
                lastDragSample = (location: dragValue.location, time: now)
                let update = press.move(
                    to: dragValue.location,
                    currentIndex: player.activeRowIndex,
                    tokenCount: rowCount,
                    velocityX: velocityX,
                    orientation: orientation
                )
                apply(update)
                if press.isHolding {
                    updateBubblePhysics(at: dragValue.location, velocityX: velocityX)
                }
            }
            .onEnded { dragValue in
                let finalVelocityX = estimatedVelocityX(for: dragValue.location)
                lastDragSample = nil
                let update = press.end(
                    at: dragValue.location,
                    predictedLocation: dragValue.predictedEndLocation,
                    velocityX: finalVelocityX,
                    orientation: orientation
                )
                apply(update)
                resetBubblePhysics()
            }
    }

    private func estimatedVelocityX(for location: CGPoint) -> CGFloat {
        guard let previousSample = lastDragSample else {
            return 0
        }
        let elapsed = Date.now.timeIntervalSince(previousSample.time)
        guard elapsed > 0.004 else {
            return 0
        }
        return (location.x - previousSample.location.x) / CGFloat(elapsed)
    }

    private func updateBubblePhysics(at location: CGPoint, velocityX: CGFloat) {
        let targetAnchor = SpeedBubblePhysics.anchorPoint(for: location, in: stageSize)
        let targetStretch = SpeedBubblePhysics.velocityStretch(velocityX: velocityX)
        var anchorTransaction = Transaction()
        anchorTransaction.disablesAnimations = true
        withTransaction(anchorTransaction) {
            bubbleAnchor = targetAnchor
        }
        if abs(targetStretch - bubbleStretch) > 0.015 {
            withAnimation(SpeedBubblePhysics.morphSpring) {
                bubbleStretch = targetStretch
            }
        }
        bubbleDecayJob.schedule(after: .milliseconds(75)) {
            guard press.isHolding else {
                return
            }
            withAnimation(SpeedBubblePhysics.morphSpring) {
                bubbleStretch = 0
            }
        }
    }

    private func resetBubblePhysics() {
        bubbleDecayJob.cancel()
        withAnimation(SpeedBubblePhysics.morphSpring) {
            bubbleStretch = 0
        }
    }

    private func apply(_ update: SpeedPress.Update) {
        if update.cancelsHoldTimer {
            holdJob.cancel()
        }
        if update.startsHoldTimer {
            holdJob.schedule(after: SpeedPress.holdDelay) {
                let holdUpdate = press.hold(baseWordsPerMinute: wordsPerMinute)
                apply(holdUpdate)
            }
        }
        if let updatedSpeed = update.wordsPerMinute {
            persistSpeed(updatedSpeed)
        }
        if update.startsPlayback {
            if let location = press.bubbleLocation {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    bubbleAnchor = SpeedBubblePhysics.anchorPoint(for: location, in: stageSize)
                    bubbleStretch = 0
                }
            }
            player.play(ramping: true, advanceImmediately: true)
        }
        if update.pausesPlayback {
            player.pause()
            saveShown()
        }
        if let scrubPosition = update.scrubPosition {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                ribbonPosition = scrubPosition
            }
        }
        if let scrubIndex = update.scrubIndex {
            player.scrubRow(to: scrubIndex)
        }
        if update.coastBy != 0 {
            player.coast(by: update.coastBy)
        } else if update.scrubPosition == nil && !press.isScrubbing && player.mode == .paused {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                ribbonPosition = Double(player.activeRowIndex)
            }
        }
    }

    private func snapRibbonPosition() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            ribbonPosition = Double(player.activeRowIndex)
        }
    }

    private func persistSpeed(_ updatedSpeed: Int) {
        let clamped = SpeedPress.clampSpeed(updatedSpeed)
        player.wordsPerMinute = clamped
        if wordsPerMinute != clamped {
            wordsPerMinute = clamped
        }
    }

    private func saveShown() {
        guard let shownLine = player.shown, shownLine != lastSavedLine else {
            return
        }
        lastSavedLine = shownLine
        reader.send(.speedRead(shownLine))
    }

    private func recordSummary() {
        let summary = player.summary(
            itemID: reader.materialID,
            wordsPerMinute: wordsPerMinute,
            pauses: Self.builtInPauses.json
        )
        guard summary.words > 0 else {
            return
        }
        library.send(.recordReadingMode(summary))
    }
}

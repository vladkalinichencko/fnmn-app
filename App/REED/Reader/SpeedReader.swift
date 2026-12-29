import REEDCore
import REEDDesignSystem
import SwiftUI

enum SpeedPlayback: Equatable {
    case loading
    case paused
    case playing
    case ended
}

struct SpeedPress: Equatable {
    enum Phase: Equatable {
        case idle
        case down(start: CGPoint, current: CGPoint)
        case holding(
            start: CGPoint,
            current: CGPoint,
            baseWordsPerMinute: Int,
            isAdjustingSpeed: Bool
        )
        case scrubbing(start: CGPoint, current: CGPoint, anchorIndex: Int)
    }

    struct Update: Equatable {
        var startsHoldTimer = false
        var cancelsHoldTimer = false
        var startsPlayback = false
        var pausesPlayback = false
        var wordsPerMinute: Int?
        var scrubIndex: Int?
        var coastBy = 0
    }

    static let dragSlop: CGFloat = 12
    static let pointsPerFiveWPM: CGFloat = 3
    static let pointsPerWord: CGFloat = 18
    static let maxMomentumDistance: CGFloat = 216
    static let speedRange = 150...600
    static let speedStep = 5
    static let holdDelay = Duration.milliseconds(90)
    static let bubbleIdleDuration = Duration.milliseconds(1500)

    private(set) var phase = Phase.idle

    var isDown: Bool {
        if case .down = phase {
            return true
        }
        return false
    }

    var isHolding: Bool {
        if case .holding = phase {
            return true
        }
        return false
    }

    var isScrubbing: Bool {
        if case .scrubbing = phase {
            return true
        }
        return false
    }

    var isAdjustingSpeed: Bool {
        if case .holding(_, _, _, true) = phase {
            return true
        }
        return false
    }

    var baseWordsPerMinute: Int? {
        if case let .holding(_, _, baseWordsPerMinute, _) = phase {
            return baseWordsPerMinute
        }
        return nil
    }

    var bubbleLocation: CGPoint? {
        if case let .holding(_, current, _, _) = phase {
            return current
        }
        return nil
    }

    mutating func land(at location: CGPoint) -> Update {
        guard phase == .idle else {
            return Update()
        }
        phase = .down(start: location, current: location)
        return Update(startsHoldTimer: true)
    }

    mutating func hold(baseWordsPerMinute: Int) -> Update {
        guard case let .down(start, current) = phase else {
            return Update()
        }
        phase = .holding(
            start: start,
            current: current,
            baseWordsPerMinute: Self.clampSpeed(baseWordsPerMinute),
            isAdjustingSpeed: false
        )
        return Update(startsPlayback: true)
    }

    mutating func move(
        to location: CGPoint,
        currentIndex: Int,
        tokenCount: Int,
        velocityX: CGFloat = 0
    ) -> Update {
        switch phase {
        case .idle:
            return land(at: location)

        case let .down(start, _):
            let deltaX = location.x - start.x
            let deltaY = location.y - start.y
            if abs(deltaX) > Self.dragSlop && abs(deltaX) >= abs(deltaY) {
                phase = .scrubbing(start: start, current: location, anchorIndex: currentIndex)
                let targetIndex = Self.scrubIndex(
                    anchor: currentIndex,
                    deltaX: deltaX,
                    tokenCount: tokenCount
                )
                return Update(cancelsHoldTimer: true, scrubIndex: targetIndex)
            }
            phase = .down(start: start, current: location)
            return Update()

        case let .holding(start, _, baseWordsPerMinute, wasAdjusting):
            let deltaX = location.x - start.x
            let isAdjusting = wasAdjusting || abs(deltaX) > Self.dragSlop
            phase = .holding(
                start: start,
                current: location,
                baseWordsPerMinute: baseWordsPerMinute,
                isAdjustingSpeed: isAdjusting
            )
            guard isAdjusting else {
                return Update()
            }
            let effectiveDeltaX = deltaX > 0
                ? max(deltaX - Self.dragSlop, 0)
                : min(deltaX + Self.dragSlop, 0)
            let updatedSpeed = Self.adjustedSpeed(
                from: baseWordsPerMinute,
                deltaX: effectiveDeltaX,
                velocityX: velocityX
            )
            return Update(wordsPerMinute: updatedSpeed)

        case let .scrubbing(start, _, anchorIndex):
            phase = .scrubbing(start: start, current: location, anchorIndex: anchorIndex)
            let targetIndex = Self.scrubIndex(
                anchor: anchorIndex,
                deltaX: location.x - start.x,
                tokenCount: tokenCount
            )
            return Update(scrubIndex: targetIndex)
        }
    }

    mutating func end(predictedLocation: CGPoint) -> Update {
        switch phase {
        case .idle:
            return Update()

        case .down:
            phase = .idle
            return Update(cancelsHoldTimer: true, pausesPlayback: true)

        case .holding:
            phase = .idle
            return Update(pausesPlayback: true)

        case let .scrubbing(_, current, _):
            phase = .idle
            let extraDeltaX = predictedLocation.x - current.x
            let clampedDeltaX = min(
                max(extraDeltaX, -Self.maxMomentumDistance),
                Self.maxMomentumDistance
            )
            let coastBy = Int((-clampedDeltaX / Self.pointsPerWord).rounded())
            return Update(coastBy: coastBy)
        }
    }

    mutating func cancel() -> Update {
        guard phase != .idle else {
            return Update()
        }
        phase = .idle
        return Update(cancelsHoldTimer: true, pausesPlayback: true)
    }

    static func clampSpeed(_ wordsPerMinute: Int) -> Int {
        min(max(wordsPerMinute, speedRange.lowerBound), speedRange.upperBound)
    }

    static func adjustedSpeed(
        from baseWordsPerMinute: Int,
        deltaX: CGFloat,
        velocityX: CGFloat = 0
    ) -> Int {
        let sign: CGFloat = deltaX >= 0 ? 1 : -1
        let magnitude = abs(deltaX)
        let linearSteps = magnitude / pointsPerFiveWPM
        let acceleratedSteps = (magnitude * magnitude) / (pointsPerFiveWPM * 75)
        let velocityBoost = min(abs(velocityX) / 280, 1.8) * (magnitude > 0 ? 6 : 0)
        let signedVelocity = velocityX >= 0 ? velocityBoost : -velocityBoost
        let rawSteps = sign * (linearSteps + acceleratedSteps) + signedVelocity
        let roundedSteps = Int(rawSteps.rounded())
        return clampSpeed(baseWordsPerMinute + roundedSteps * speedStep)
    }

    static func scrubIndex(
        anchor: Int,
        deltaX: CGFloat,
        tokenCount: Int
    ) -> Int {
        guard tokenCount > 0 else {
            return 0
        }
        let wordOffset = Int((-deltaX / pointsPerWord).rounded())
        return min(max(anchor + wordOffset, 0), tokenCount - 1)
    }
}

@MainActor @Observable
final class SpeedPlayer {
    private(set) var text: SpeedText?
    private(set) var frame = 0..<0
    private(set) var mode = SpeedPlayback.loading
    private var furthest: Int?
    var wordsPerMinute = 250
    var pauseProfile = SpeedPauseProfile()
    var wordsPerFrame = 1 {
        didSet {
            if mode != .playing, let text {
                frame = text.frame(at: frame.lowerBound, words: wordsPerFrame)
            }
        }
    }
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var coastTask: Task<Void, Never>?
    @ObservationIgnored private var rampStartedAt: Date?
    private(set) var backs = 0
    private(set) var scrubTick = 0
    private(set) var scrubDirection = 1
    @ObservationIgnored private var startIndex = 0
    @ObservationIgnored private var priorShownWords = 0
    @ObservationIgnored private var reportedWords = 0
    @ObservationIgnored private var reportedBacks = 0
    @ObservationIgnored private var reportedAt = Date.now

    var isPlaying: Bool {
        mode == .playing
    }

    func load(_ document: ReaderDocument, from start: ReadingLine) async {
        guard text == nil else {
            return
        }
        reportedAt = .now
        let loadedText = await Task.detached(priority: .userInitiated) {
            SpeedText(document: document)
        }.value
        let initialIndex = loadedText.startIndex(for: start)
        startIndex = initialIndex
        text = loadedText
        frame = loadedText.frame(at: initialIndex, words: wordsPerFrame)
        enter(.paused)
    }

    func jump(toHeading piece: Int, in document: ReaderDocument) async {
        enter(.paused)
        if let currentText = text,
           let targetIndex = currentText.tokens.firstIndex(where: { $0.block >= piece }) {
            let priorCount = furthest.map { max($0 - startIndex + 1, 0) } ?? 0
            priorShownWords += priorCount
            furthest = nil
            startIndex = targetIndex
            show(targetIndex)
            return
        }
        let reloadedText = await Task.detached(priority: .userInitiated) {
            SpeedText(document: document)
        }.value
        let targetIndex = reloadedText.startIndex(for: ReadingLine(piece: piece, fraction: 0))
        priorShownWords += furthest.map { max($0 - startIndex + 1, 0) } ?? 0
        furthest = nil
        startIndex = targetIndex
        text = reloadedText
        frame = reloadedText.frame(at: targetIndex, words: wordsPerFrame)
        markShown()
        enter(.paused)
    }

    var token: SpeedToken? {
        guard let text, text.tokens.indices.contains(frame.lowerBound) else {
            return nil
        }
        return text.tokens[frame.lowerBound]
    }

    var isAtEnd: Bool {
        guard let text else {
            return true
        }
        return frame.upperBound >= text.tokens.count
    }

    var canStepBackward: Bool {
        text != nil && frame.lowerBound > 0
    }

    var canStepForward: Bool {
        guard let text else {
            return false
        }
        return frame.lowerBound + 1 < text.tokens.count
    }

    var shown: ReadingLine? {
        guard furthest != nil, let lastWord = text?.tokens[frame].last else {
            return nil
        }
        return ReadingLine(piece: lastWord.block, fraction: lastWord.share)
    }

    func toggle() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play(ramping: Bool = true) {
        guard mode != .playing, let text, !frame.isEmpty else {
            return
        }
        if mode == .ended {
            show(text.sentenceStart(before: frame.upperBound))
        } else {
            markShown()
        }
        rampStartedAt = ramping ? .now : nil
        enter(.playing)
    }

    func pause() {
        guard mode == .playing else {
            return
        }
        enter(.paused)
    }

    func scrub(to index: Int) {
        guard let text, !text.tokens.isEmpty else {
            return
        }
        enter(.paused)
        let targetIndex = text.clampedIndex(index)
        guard targetIndex != frame.lowerBound else {
            return
        }
        scrubDirection = targetIndex > frame.lowerBound ? 1 : -1
        scrubTick &+= 1
        show(targetIndex)
    }

    func scrub(by offset: Int) {
        scrub(to: frame.lowerBound + offset)
    }

    func coast(by wordDelta: Int) {
        guard wordDelta != 0, let text, !text.tokens.isEmpty else {
            return
        }
        enter(.paused)
        let direction = wordDelta > 0 ? 1 : -1
        let availableSteps = direction > 0
            ? text.tokens.count - 1 - frame.lowerBound
            : frame.lowerBound
        let stepCount = min(abs(wordDelta), max(availableSteps, 0))
        guard stepCount > 0 else {
            return
        }
        coastTask = Task { [weak self] in
            await self?.runCoast(direction: direction, steps: stepCount)
        }
    }

    func sentenceBack() {
        guard let text else {
            return
        }
        let targetTokenIndex = text.sentenceStart(before: frame.lowerBound)
        if targetTokenIndex != frame.lowerBound {
            backs += 1
        }
        jump(to: targetTokenIndex)
    }

    func summary(itemID: String, wordsPerMinute: Int, pauses: String) -> ReadingModeEvent {
        let shownTokenCount = priorShownWords + (furthest.map { max($0 - startIndex + 1, 0) } ?? 0)
        let modeEvent = ReadingModeEvent(
            itemID: itemID,
            mode: .rsvp,
            wordsPerMinute: wordsPerMinute,
            pauses: pauses,
            words: max(shownTokenCount - reportedWords, 0),
            backs: max(backs - reportedBacks, 0),
            startedAt: reportedAt,
            endedAt: .now
        )
        reportedWords = shownTokenCount
        reportedBacks = backs
        reportedAt = .now
        return modeEvent
    }

    func sentenceForward() {
        guard let nextSentenceIndex = text?.sentenceStart(after: frame.lowerBound) else {
            return
        }
        jump(to: nextSentenceIndex)
    }

    func wordBack() {
        guard frame.lowerBound > 0 else {
            return
        }
        backs += 1
        jump(to: frame.lowerBound - 1)
    }

    func wordForward() {
        guard let text, frame.lowerBound + 1 < text.tokens.count else {
            return
        }
        jump(to: frame.lowerBound + 1)
    }

    private func enter(_ nextPlayback: SpeedPlayback) {
        clock?.cancel()
        clock = nil
        coastTask?.cancel()
        coastTask = nil
        if nextPlayback != .playing {
            rampStartedAt = nil
        }
        mode = nextPlayback
        guard nextPlayback == .playing else {
            return
        }
        clock = Task { [weak self] in
            await self?.run()
        }
    }

    private func jump(to tokenIndex: Int) {
        let wasPlaying = isPlaying
        enter(.paused)
        show(tokenIndex)
        if wasPlaying {
            play(ramping: false)
        }
    }

    private func show(_ tokenIndex: Int) {
        guard let text else {
            return
        }
        frame = text.frame(at: tokenIndex, words: wordsPerFrame)
        markShown()
    }

    private func markShown() {
        guard !frame.isEmpty else {
            return
        }
        furthest = max(furthest ?? startIndex, frame.upperBound - 1)
    }

    private func run() async {
        while mode == .playing, let text {
            let elapsed = rampStartedAt.map { Date.now.timeIntervalSince($0) }
            let stepSeconds = text.duration(
                of: frame,
                wordsPerMinute: wordsPerMinute,
                pauses: pauseProfile,
                rampElapsed: elapsed
            )
            try? await Task.sleep(for: .seconds(stepSeconds))
            guard !Task.isCancelled, mode == .playing else {
                return
            }
            guard !isAtEnd else {
                enter(.ended)
                return
            }
            show(frame.upperBound)
        }
    }

    private func runCoast(direction: Int, steps: Int) async {
        let denominator = Double(max(steps - 1, 1))
        for stepIndex in 0..<steps {
            let progress = Double(stepIndex) / denominator
            let delaySeconds = 0.032 + 0.068 * progress * progress
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, mode == .paused, let text else {
                return
            }
            let nextIndex = text.clampedIndex(frame.lowerBound + direction)
            guard nextIndex != frame.lowerBound else {
                coastTask = nil
                return
            }
            scrubDirection = direction
            scrubTick &+= 1
            show(nextIndex)
        }
        coastTask = nil
    }
}

struct SpeedReader: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    let reader: ReaderCoordinator
    let start: ReadingLine
    @State private var player = SpeedPlayer()
    @State private var press = SpeedPress()
    @State private var holdTask: Task<Void, Never>?
    @State private var bubbleShowsSpeed = false
    @State private var bubbleIdleTask: Task<Void, Never>?
    @State private var lastDragSample: (location: CGPoint, time: Date)?
    @State private var stageSize = CGSize.zero
    @AppStorage private var wordsPerMinute: Int
    @AppStorage private var wordsPerFrame: Int
    @AppStorage private var pauseProfileJSON: String
    @AppStorage(ReaderAppearance.fontKey) private var font = ReaderFont.system
    @AppStorage(ReaderAppearance.typeSizeKey) private var typeSize = ReaderAppearance.defaultSize
    @AppStorage(ReaderAppearance.backgroundKey) private var background = ReaderBackground.plain

    init(reader: ReaderCoordinator, start: ReadingLine) {
        self.reader = reader
        self.start = start
        let kind = reader.kind
        _wordsPerMinute = AppStorage(wrappedValue: 250, ReaderAppearance.SpeedSetting.wordsPerMinute.key(kind))
        _wordsPerFrame = AppStorage(wrappedValue: 1, ReaderAppearance.SpeedSetting.wordsPerFrame.key(kind))
        _pauseProfileJSON = AppStorage(wrappedValue: "", ReaderAppearance.SpeedSetting.pauses.key(kind))
    }

    private static let bubbleHalfWidth: CGFloat = 68
    private static let bubbleHalfHeight: CGFloat = 24
    private static let bubbleVerticalOffset: CGFloat = 72
    private static let controlStep = 25

    var body: some View {
        VStack(spacing: 0) {
            bar
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(ReaderAppearanceModifier())
            controls
                .padding(.bottom, REEDSpacing.sm)
            chapterProgressBar
                .padding(.bottom, REEDSpacing.xs)
        }
        .padding(.horizontal, REEDSpacing.gutter)
        .background(background.canvas)
        .tint(REEDColor.accent)
        .environment(reader)
        .task {
            player.wordsPerMinute = wordsPerMinute
            player.wordsPerFrame = wordsPerFrame
            player.pauseProfile = pauseProfile
            await player.load(reader.document, from: start)
        }
        .onChange(of: wordsPerMinute) { player.wordsPerMinute = wordsPerMinute }
        .onChange(of: wordsPerFrame) { player.wordsPerFrame = wordsPerFrame }
        .onChange(of: pauseProfileJSON) { player.pauseProfile = pauseProfile }
        .onChange(of: scenePhase) {
            guard scenePhase != .active else {
                return
            }
            apply(press.cancel())
            saveShown()
            if scenePhase == .background {
                recordSummary()
            }
        }
        .onDisappear {
            apply(press.cancel())
            recordSummary()
        }
    }

    private var bar: some View {
        GlassEffectContainer(spacing: REEDSpacing.md) {
            HStack(spacing: REEDSpacing.sm) {
                Button("Done") {
                    apply(press.cancel())
                    saveShown()
                    reader.send(.speedReading(false))
                }
                .buttonStyle(.glass)
                chapterMenu
                    .frame(maxWidth: .infinity)
                Menu("Speed Reading Options", systemImage: "slider.horizontal.3") {
                    Menu("Pauses", systemImage: "pause.circle") {
                        ForEach(SpeedPauseKind.allCases, id: \.self) { kind in
                            Section(kind.name) {
                                Picker("Level", selection: Binding(
                                    get: { pauseProfile[kind] },
                                    set: { set($0, for: kind) }
                                )) {
                                    ForEach(SpeedPauseLevel.allCases, id: \.self) { level in
                                        Text(level.name).tag(level)
                                    }
                                }
                                Text(kind.detail)
                            }
                        }
                    }
                    ReaderAppearanceControls(showsColumn: false)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
            }
            .controlSize(.large)
        }
        .padding(.top, REEDSpacing.sm)
    }

    @ViewBuilder
    private var chapterMenu: some View {
        let activeBlock = player.token?.block ?? start.piece
        let title = sectionTitle(of: activeBlock)

        if reader.document.headings.isEmpty {
            Text(title)
                .font(.headline)
                .lineLimit(1)
        } else {
            let activeHeadingPiece = reader.document.heading(before: activeBlock)?.index
            let baseLevel = reader.document.headings.map(\.level).min() ?? 1

            Menu {
                ForEach(reader.document.headings) { heading in
                    let indent = String(repeating: "   ", count: max(heading.level - baseLevel, 0))
                    let headingTitle = reader.headingTitle(at: heading.piece)
                        ?? MarkedMarkdown.plainText(heading.title, baseURL: nil)

                    Button {
                        apply(press.cancel())
                        Task {
                            await player.jump(toHeading: heading.piece, in: reader.document)
                        }
                    } label: {
                        if heading.piece == activeHeadingPiece {
                            Label(indent + headingTitle, systemImage: "checkmark")
                        } else {
                            Text(indent + headingTitle)
                        }
                    }
                }
            } label: {
                HStack(spacing: REEDSpacing.xs) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.vertical, REEDSpacing.xs)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private var pauseProfile: SpeedPauseProfile {
        SpeedPauseProfile(json: pauseProfileJSON)
    }

    private func set(_ level: SpeedPauseLevel, for kind: SpeedPauseKind) {
        var updatedProfile = pauseProfile
        updatedProfile.set(level, for: kind)
        pauseProfileJSON = updatedProfile.json
    }

    private var chapterProgressBar: some View {
        let progress = currentChapterProgress
        return REEDProgressLine(progress: progress)
            .animation(REEDMotion.smooth, value: progress)
    }

    private var currentChapterProgress: Double {
        guard let activeToken = player.token else {
            return 0
        }
        return SpeedText.chapterProgress(
            at: activeToken.block,
            share: activeToken.share,
            in: reader.document
        )
    }

    @ViewBuilder
    private var stage: some View {
        if let speedText = player.text {
            if let activeToken = player.token {
                words(in: speedText, token: activeToken)
            } else {
                Text("Nothing left to read.")
                    .foregroundStyle(.secondary)
            }
        } else {
            REEDLoadingView()
        }
    }

    private func words(in speedText: SpeedText, token: SpeedToken) -> some View {
        let frame = player.frame
        let displayedWords = speedText.tokens[frame].map(\.text).joined(separator: " ")
        let previousToken = frame.lowerBound > 0 ? speedText.tokens[frame.lowerBound - 1] : nil
        let nextToken = frame.upperBound < speedText.tokens.count ? speedText.tokens[frame.upperBound] : nil
        let adjacentWordText = { (neighborToken: SpeedToken?) in
            neighborToken.flatMap { $0.block != token.block ? nil : $0.text } ?? ""
        }
        let aboveContext = scrubContextLine(in: speedText, before: frame.lowerBound, block: token.block)
        let belowContext = scrubContextLine(in: speedText, after: frame.upperBound, block: token.block)
        let slideOffset: CGFloat = player.scrubDirection >= 0 ? 18 : -18

        return ZStack {
            if press.isScrubbing {
                VStack(spacing: REEDSpacing.section) {
                    if !aboveContext.isEmpty {
                        Text(aboveContext)
                            .font(font.font(.body))
                            .foregroundStyle(Color(uiColor: .tertiaryLabel))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, REEDSpacing.md)
                    }
                    Spacer()
                        .frame(height: 64)
                    if !belowContext.isEmpty {
                        Text(belowContext)
                            .font(font.font(.body))
                            .foregroundStyle(Color(uiColor: .tertiaryLabel))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, REEDSpacing.md)
                    }
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            PivotWord(
                text: displayedWords,
                before: adjacentWordText(previousToken),
                after: adjacentWordText(nextToken)
            )
            .font(font.font(.largeTitle, scale: ReaderAppearance.sizeScale(for: typeSize)))
            .id(frame.lowerBound)
            .transition(
                press.isScrubbing
                    ? .asymmetric(
                        insertion: .opacity.combined(with: .offset(x: slideOffset)),
                        removal: .opacity.combined(with: .offset(x: -slideOffset))
                    )
                    : .opacity
            )
        }
        .animation(press.isScrubbing ? REEDMotion.snappy : nil, value: frame.lowerBound)
        .animation(REEDMotion.snappy, value: press.isScrubbing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            stageSize = size
        }
        .overlay(alignment: .topLeading) {
            if let location = press.bubbleLocation {
                speedBubble(at: location)
                    .transition(.opacity.combined(with: .scale(scale: 0.86)))
            }
        }
        .animation(REEDMotion.snappy, value: press.isHolding)
        .sensoryFeedback(.selection, trigger: player.scrubTick)
        .gesture(stageGesture(tokenCount: speedText.tokens.count))
        .accessibilityElement()
        .accessibilityLabel(displayedWords)
        .accessibilityHint("Hold to play, or activate to toggle playback")
        .accessibilityAction { player.toggle() }
    }

    private func scrubContextLine(in speedText: SpeedText, before index: Int, block: Int) -> String {
        let lowerBound = max(index - 9, 0)
        guard lowerBound < index else {
            return ""
        }
        return speedText.tokens[lowerBound..<index]
            .filter { $0.block == block }
            .map(\.text)
            .joined(separator: " ")
    }

    private func scrubContextLine(in speedText: SpeedText, after index: Int, block: Int) -> String {
        let upperBound = min(index + 9, speedText.tokens.count)
        guard index < upperBound else {
            return ""
        }
        return speedText.tokens[index..<upperBound]
            .filter { $0.block == block }
            .map(\.text)
            .joined(separator: " ")
    }

    private func speedBubble(at location: CGPoint) -> some View {
        let clampedX = min(
            max(location.x, Self.bubbleHalfWidth),
            max(stageSize.width - Self.bubbleHalfWidth, Self.bubbleHalfWidth)
        )
        let clampedY = max(location.y - Self.bubbleVerticalOffset, Self.bubbleHalfHeight)

        return Group {
            if bubbleShowsSpeed {
                Text("\(wordsPerMinute)")
                    .font(.title2.weight(.bold).monospacedDigit())
                    .contentTransition(.numericText(value: Double(wordsPerMinute)))
            } else {
                Image(systemName: "play.fill")
                    .font(.title3.weight(.semibold))
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, bubbleShowsSpeed ? REEDSpacing.md : REEDSpacing.sm)
        .padding(.vertical, REEDSpacing.sm)
        .frame(minWidth: 48, minHeight: 48)
        .glassEffect(.regular, in: Capsule())
        .position(x: clampedX, y: clampedY)
        .animation(REEDMotion.snappy, value: bubbleShowsSpeed)
        .animation(REEDMotion.snappy, value: wordsPerMinute)
        .allowsHitTesting(false)
    }

    private func stageGesture(tokenCount: Int) -> some Gesture {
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
                    currentIndex: player.frame.lowerBound,
                    tokenCount: tokenCount,
                    velocityX: velocityX
                )
                apply(update)
            }
            .onEnded { dragValue in
                lastDragSample = nil
                let update = press.end(predictedLocation: dragValue.predictedEndLocation)
                apply(update)
            }
    }

    private func apply(_ update: SpeedPress.Update) {
        if update.cancelsHoldTimer {
            holdTask?.cancel()
            holdTask = nil
        }
        if update.startsHoldTimer {
            holdTask?.cancel()
            holdTask = Task { @MainActor in
                try? await Task.sleep(for: SpeedPress.holdDelay)
                guard !Task.isCancelled else {
                    return
                }
                let holdUpdate = press.hold(baseWordsPerMinute: wordsPerMinute)
                apply(holdUpdate)
            }
        }
        if let updatedSpeed = update.wordsPerMinute {
            bubbleShowsSpeed = true
            scheduleBubbleIdleRevert()
            if updatedSpeed != wordsPerMinute {
                wordsPerMinute = updatedSpeed
                player.wordsPerMinute = updatedSpeed
            }
        }
        if update.startsPlayback {
            bubbleShowsSpeed = false
            bubbleIdleTask?.cancel()
            bubbleIdleTask = nil
            player.play(ramping: true)
        }
        if update.pausesPlayback {
            bubbleShowsSpeed = false
            bubbleIdleTask?.cancel()
            bubbleIdleTask = nil
            player.pause()
        }
        if let scrubIndex = update.scrubIndex {
            player.scrub(to: scrubIndex)
        }
        if update.coastBy != 0 {
            player.coast(by: update.coastBy)
        }
    }

    private func scheduleBubbleIdleRevert() {
        bubbleIdleTask?.cancel()
        bubbleIdleTask = Task { @MainActor in
            try? await Task.sleep(for: SpeedPress.bubbleIdleDuration)
            guard !Task.isCancelled, press.isHolding else {
                return
            }
            bubbleShowsSpeed = false
            bubbleIdleTask = nil
        }
    }

    private var controls: some View {
        HStack {
            Button("Slower", systemImage: "minus") {
                wordsPerMinute = max(wordsPerMinute - Self.controlStep, SpeedPress.speedRange.lowerBound)
            }
            .disabled(wordsPerMinute <= SpeedPress.speedRange.lowerBound)
            Text("\(wordsPerMinute) wpm")
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(wordsPerMinute)))
                .frame(minWidth: 80)
            Button("Faster", systemImage: "plus") {
                wordsPerMinute = min(wordsPerMinute + Self.controlStep, SpeedPress.speedRange.upperBound)
            }
            .disabled(wordsPerMinute >= SpeedPress.speedRange.upperBound)
            Spacer()
            Picker("Words at Once", selection: $wordsPerFrame) {
                Text("1 word").tag(1)
                Text("2 words").tag(2)
            }
            .pickerStyle(.segmented)
            .fixedSize()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .controlSize(.large)
        .animation(REEDMotion.snappy, value: wordsPerMinute)
    }

    private func sectionTitle(of block: Int) -> String {
        reader.sectionTitle(before: block)
    }

    private func saveShown() {
        if let shownLine = player.shown {
            reader.send(.speedRead(shownLine))
        }
    }

    private func recordSummary() {
        let summary = player.summary(itemID: reader.materialID, wordsPerMinute: wordsPerMinute, pauses: pauseProfile.json)
        guard summary.words > 0 else {
            return
        }
        Task { await library.recordReadingMode(summary) }
    }
}

private struct PivotWord: View {
    let text: String
    let before: String
    let after: String

    var body: some View {
        PivotLayout {
            Text(Self.attributed(before: before, word: wordPrefix))
                .lineLimit(1)
                .minimumScaleFactor(0.15)
            Text(wordPivot)
                .lineLimit(1)
                .minimumScaleFactor(0.15)
                .fontWeight(.bold)
                .foregroundStyle(REEDColor.accent)
            Text(Self.attributed(suffix: wordSuffix, after: after))
                .lineLimit(1)
                .minimumScaleFactor(0.15)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var characters: [Character] {
        Array(text)
    }

    private var pivot: Int {
        SpeedText.pivot(of: text)
    }

    private var wordPrefix: String {
        String(characters.prefix(pivot))
    }

    private var wordPivot: String {
        characters.indices.contains(pivot) ? String(characters[pivot]) : ""
    }

    private var wordSuffix: String {
        characters.indices.contains(pivot) ? String(characters.dropFirst(pivot + 1)) : ""
    }

    private static func attributed(before: String, word: String) -> AttributedString {
        var result = AttributedString()
        if !before.isEmpty {
            var dim = AttributedString(before + " ")
            dim.foregroundColor = Color(uiColor: .tertiaryLabel)
            result.append(dim)
        }
        result.append(AttributedString(word))
        return result
    }

    private static func attributed(suffix: String, after: String) -> AttributedString {
        var result = AttributedString(suffix)
        if !after.isEmpty {
            var dim = AttributedString(" " + after)
            dim.foregroundColor = Color(uiColor: .tertiaryLabel)
            result.append(dim)
        }
        return result
    }
}

private struct PivotLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let idealContainerSize = idealSize(of: subviews)
        return CGSize(
            width: proposal.width ?? idealContainerSize.width,
            height: proposal.height ?? idealContainerSize.height
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else {
            return
        }

        let subviewSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let totalWidth = max(subviewSizes.reduce(0) { $0 + $1.width }, 1)
        let fitScale = max(min(bounds.width / totalWidth, 1), 0.15)
        let scaledSizes = subviewSizes.map {
            CGSize(width: $0.width * fitScale, height: $0.height * fitScale)
        }
        let totalScaledWidth = scaledSizes.reduce(0) { $0 + $1.width }
        let minimumOriginX = bounds.minX
        let maximumOriginX = bounds.maxX - totalScaledWidth
        let centeredOriginX = bounds.midX - scaledSizes[1].width / 2 - scaledSizes[0].width
        var currentOriginX = min(max(centeredOriginX, minimumOriginX), max(maximumOriginX, minimumOriginX))

        for (index, subview) in subviews.enumerated() {
            let subviewSize = scaledSizes[index]
            subview.place(
                at: CGPoint(x: currentOriginX, y: bounds.midY - subviewSize.height / 2),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: subviewSize.width, height: subviewSize.height)
            )
            currentOriginX += subviewSize.width
        }
    }

    private func idealSize(of subviews: Subviews) -> CGSize {
        var totalSize = CGSize.zero
        for subview in subviews {
            let subviewSize = subview.sizeThatFits(.unspecified)
            totalSize.width += subviewSize.width
            totalSize.height = max(totalSize.height, subviewSize.height)
        }
        return totalSize
    }
}

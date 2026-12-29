import REEDCore
import REEDDesignSystem
import SwiftUI

enum SpeedPlayback: Equatable {
    case loading
    case paused
    case playing
    case ended
}

enum SpeedBubblePhysics {
    static let followSpring = Animation.spring(response: 0.26, dampingFraction: 0.62)
    static let tiltSpring = Animation.spring(response: 0.30, dampingFraction: 0.50)
    static let edgeCoefficient: CGFloat = 0.24
    static let edgeLimit: CGFloat = 42
    static let maxTiltDegrees = 11.0
    static let maxStretch: CGFloat = 0.08
    static let horizontalMargin: CGFloat = 52
    static let topMargin: CGFloat = 44
    static let verticalOffset: CGFloat = 52

    static func rubberBand(
        value: CGFloat,
        minBound: CGFloat,
        maxBound: CGFloat,
        coefficient: CGFloat = edgeCoefficient,
        limit: CGFloat = edgeLimit
    ) -> CGFloat {
        guard limit > 0, coefficient > 0 else {
            return min(max(value, minBound), maxBound)
        }
        if value < minBound {
            let overshoot = minBound - value
            let resisted = (1 - (1 / ((overshoot * coefficient / limit) + 1))) * limit
            return minBound - resisted
        }
        if value > maxBound {
            let overshoot = value - maxBound
            let resisted = (1 - (1 / ((overshoot * coefficient / limit) + 1))) * limit
            return maxBound + resisted
        }
        return value
    }

    static func tiltAngle(velocityX: CGFloat, maxDegrees: Double = maxTiltDegrees) -> Double {
        -tanh(Double(velocityX) / 620) * maxDegrees
    }

    static func velocityStretch(velocityX: CGFloat, maxStretch: CGFloat = maxStretch) -> CGFloat {
        CGFloat(min(abs(velocityX) / 2600, 1)) * maxStretch
    }

    static func anchorPoint(
        for location: CGPoint,
        in stageSize: CGSize
    ) -> CGPoint {
        let minX = min(horizontalMargin, stageSize.width / 2)
        let maxX = max(stageSize.width - horizontalMargin, minX)
        let clampedX = rubberBand(
            value: location.x,
            minBound: minX,
            maxBound: maxX
        )
        let targetY = location.y - verticalOffset
        let minY = min(topMargin, max(stageSize.height, topMargin))
        let maxY = max(stageSize.height - 16, minY)
        let clampedY = rubberBand(
            value: targetY,
            minBound: minY,
            maxBound: maxY,
            coefficient: 0.28,
            limit: 34
        )
        return CGPoint(x: clampedX, y: clampedY)
    }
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
        var scrubPosition: Double?
        var coastBy = 0
    }

    static let dragSlop: CGFloat = 12
    static let pointsPerFiveWPM: CGFloat = 3
    static let pointsPerWord: CGFloat = 18
    static let pointsPerWordVertical: CGFloat = 30
    static let maxMomentumDistance: CGFloat = 216
    static let speedRange = 150...600
    static let speedStep = 5
    static let holdDelay = Duration.milliseconds(25)
    static let bubbleIdleDuration = Duration.milliseconds(1500)
    static let bubbleRevealAnimation = Animation.spring(response: 0.14, dampingFraction: 0.72)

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

    static func pointsPerWord(for orientation: SpeedOrientation) -> CGFloat {
        switch orientation {
        case .horizontal:
            return pointsPerWord
        case .vertical:
            return pointsPerWordVertical
        }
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
        velocityX: CGFloat = 0,
        orientation: SpeedOrientation = .horizontal
    ) -> Update {
        switch phase {
        case .idle:
            return land(at: location)

        case let .down(start, _):
            let deltaX = location.x - start.x
            let deltaY = location.y - start.y
            let primaryDelta = orientation == .horizontal ? deltaX : deltaY
            let crossDelta = orientation == .horizontal ? deltaY : deltaX
            if abs(primaryDelta) > Self.dragSlop && abs(primaryDelta) >= abs(crossDelta) {
                phase = .scrubbing(start: start, current: location, anchorIndex: currentIndex)
                let continuousPosition = Self.scrubPosition(
                    anchor: currentIndex,
                    delta: primaryDelta,
                    itemCount: tokenCount,
                    orientation: orientation
                )
                let targetIndex = Self.scrubIndex(
                    anchor: currentIndex,
                    delta: primaryDelta,
                    itemCount: tokenCount,
                    orientation: orientation
                )
                return Update(
                    cancelsHoldTimer: true,
                    scrubIndex: targetIndex,
                    scrubPosition: continuousPosition
                )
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
            let updatedSpeed = Self.speedUpdate(
                from: baseWordsPerMinute,
                deltaX: deltaX,
                velocityX: velocityX
            )
            return Update(wordsPerMinute: updatedSpeed)

        case let .scrubbing(start, _, anchorIndex):
            phase = .scrubbing(start: start, current: location, anchorIndex: anchorIndex)
            let primaryDelta = orientation == .horizontal
                ? location.x - start.x
                : location.y - start.y
            let continuousPosition = Self.scrubPosition(
                anchor: anchorIndex,
                delta: primaryDelta,
                itemCount: tokenCount,
                orientation: orientation
            )
            let targetIndex = Self.scrubIndex(
                anchor: anchorIndex,
                delta: primaryDelta,
                itemCount: tokenCount,
                orientation: orientation
            )
            return Update(
                scrubIndex: targetIndex,
                scrubPosition: continuousPosition
            )
        }
    }

    mutating func end(
        at location: CGPoint? = nil,
        predictedLocation: CGPoint,
        velocityX: CGFloat = 0,
        orientation: SpeedOrientation = .horizontal
    ) -> Update {
        switch phase {
        case .idle:
            return Update()

        case .down:
            phase = .idle
            return Update(cancelsHoldTimer: true, pausesPlayback: true)

        case let .holding(start, current, baseWordsPerMinute, wasAdjusting):
            phase = .idle
            let finalPoint = location ?? current
            let deltaX = finalPoint.x - start.x
            if wasAdjusting || abs(deltaX) > Self.dragSlop {
                let finalSpeed = Self.speedUpdate(
                    from: baseWordsPerMinute,
                    deltaX: deltaX,
                    velocityX: velocityX
                )
                return Update(pausesPlayback: true, wordsPerMinute: finalSpeed)
            }
            return Update(pausesPlayback: true)

        case let .scrubbing(_, current, _):
            phase = .idle
            let extraDelta = orientation == .horizontal
                ? predictedLocation.x - current.x
                : predictedLocation.y - current.y
            let clampedDelta = min(
                max(extraDelta, -Self.maxMomentumDistance),
                Self.maxMomentumDistance
            )
            let stepPoints = Self.pointsPerWord(for: orientation)
            let coastBy = Int((-clampedDelta / stepPoints).rounded())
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

    private static func speedUpdate(
        from baseWordsPerMinute: Int,
        deltaX: CGFloat,
        velocityX: CGFloat
    ) -> Int {
        let effectiveDeltaX = deltaX > 0
            ? max(deltaX - dragSlop, 0)
            : min(deltaX + dragSlop, 0)
        return adjustedSpeed(
            from: baseWordsPerMinute,
            deltaX: effectiveDeltaX,
            velocityX: velocityX
        )
    }

    static func scrubIndex(
        anchor: Int,
        delta: CGFloat,
        itemCount: Int,
        orientation: SpeedOrientation = .horizontal
    ) -> Int {
        guard itemCount > 0 else {
            return 0
        }
        let stepPoints = pointsPerWord(for: orientation)
        let wordOffset = Int((-delta / stepPoints).rounded())
        return min(max(anchor + wordOffset, 0), itemCount - 1)
    }

    static func scrubIndex(
        anchor: Int,
        deltaX: CGFloat,
        tokenCount: Int
    ) -> Int {
        scrubIndex(
            anchor: anchor,
            delta: deltaX,
            itemCount: tokenCount,
            orientation: .horizontal
        )
    }

    static func scrubPosition(
        anchor: Int,
        delta: CGFloat,
        itemCount: Int,
        orientation: SpeedOrientation = .horizontal
    ) -> Double {
        guard itemCount > 0 else {
            return 0
        }
        let stepPoints = pointsPerWord(for: orientation)
        let rawPosition = CGFloat(anchor) + (-delta / stepPoints)
        let damped = SpeedBubblePhysics.rubberBand(
            value: rawPosition,
            minBound: 0,
            maxBound: CGFloat(itemCount - 1),
            coefficient: 0.30,
            limit: 0.75
        )
        return Double(damped)
    }
}

@MainActor @Observable
final class SpeedPlayer {
    private(set) var text: SpeedText?
    private(set) var rows: [SpeedRow] = []
    private(set) var activeRowIndex = 0
    private(set) var frame = 0..<0
    private(set) var mode = SpeedPlayback.loading
    private var furthest: Int?
    var wordsPerMinute = 250
    var pauseProfile = SpeedPauseProfile()
    var orientation = SpeedOrientation.horizontal {
        didSet {
            guard orientation != oldValue else {
                return
            }
            rebuildRows(preservingToken: frame.lowerBound)
        }
    }
    var wordsPerFrame = 1 {
        didSet {
            if mode != .playing, let text {
                frame = text.frame(at: frame.lowerBound, words: wordsPerFrame)
            }
        }
    }
    @ObservationIgnored private var cachedVerticalRows: [SpeedRow] = []
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var coastTask: Task<Void, Never>?
    @ObservationIgnored private var rampStartedAt: Date?
    @ObservationIgnored private var advanceFirstBeat = false
    private(set) var backs = 0
    private(set) var scrubTick = 0
    private(set) var scrubDirection = 1
    private(set) var isCoasting = false
    private(set) var lastStepDuration = 0.09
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
        let loaded = await Task.detached(priority: .userInitiated) {
            let speedText = SpeedText(document: document)
            let vertical = speedText.rows(for: .vertical)
            return (speedText, vertical)
        }.value
        let loadedText = loaded.0
        cachedVerticalRows = loaded.1
        let initialIndex = loadedText.startIndex(for: start)
        startIndex = initialIndex
        text = loadedText
        rebuildRows(preservingToken: initialIndex)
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
        let reloaded = await Task.detached(priority: .userInitiated) {
            let speedText = SpeedText(document: document)
            let vertical = speedText.rows(for: .vertical)
            return (speedText, vertical)
        }.value
        let reloadedText = reloaded.0
        cachedVerticalRows = reloaded.1
        let targetIndex = reloadedText.startIndex(for: ReadingLine(piece: piece, fraction: 0))
        priorShownWords += furthest.map { max($0 - startIndex + 1, 0) } ?? 0
        furthest = nil
        startIndex = targetIndex
        text = reloadedText
        rebuildRows(preservingToken: targetIndex)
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

    func play(ramping: Bool = true, advanceImmediately: Bool = false) {
        guard mode != .playing, let text, !frame.isEmpty else {
            return
        }
        if mode == .ended {
            show(text.sentenceStart(before: frame.upperBound))
            advanceFirstBeat = false
        } else {
            markShown()
            advanceFirstBeat = advanceImmediately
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

    func scrubRow(to rowIndex: Int) {
        guard !rows.isEmpty else {
            return
        }
        enter(.paused)
        let clampedRow = min(max(rowIndex, 0), rows.count - 1)
        guard clampedRow != activeRowIndex else {
            return
        }
        scrubDirection = clampedRow > activeRowIndex ? 1 : -1
        scrubTick &+= 1
        showRow(clampedRow)
    }

    func scrub(by offset: Int) {
        scrub(to: frame.lowerBound + offset)
    }

    func coast(by rowDelta: Int) {
        guard rowDelta != 0, !rows.isEmpty else {
            return
        }
        enter(.paused)
        let direction = rowDelta > 0 ? 1 : -1
        let availableSteps = direction > 0
            ? rows.count - 1 - activeRowIndex
            : activeRowIndex
        let stepCount = min(abs(rowDelta), max(availableSteps, 0))
        guard stepCount > 0 else {
            return
        }
        isCoasting = true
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

    private func rebuildRows(preservingToken tokenIndex: Int) {
        guard let text else {
            rows = []
            activeRowIndex = 0
            frame = 0..<0
            return
        }
        let builtRows: [SpeedRow] = switch orientation {
        case .horizontal:
            text.rows(for: .horizontal)
        case .vertical:
            cachedVerticalRows.isEmpty ? text.rows(for: .vertical) : cachedVerticalRows
        }
        rows = builtRows
        let clampedToken = text.clampedIndex(tokenIndex)
        let rowIndex = SpeedText.rowIndex(forToken: clampedToken, in: builtRows)
        activeRowIndex = rowIndex
        if builtRows.indices.contains(rowIndex) {
            frame = builtRows[rowIndex].range
        } else {
            frame = 0..<0
        }
    }

    private func enter(_ nextPlayback: SpeedPlayback) {
        clock?.cancel()
        clock = nil
        coastTask?.cancel()
        coastTask = nil
        isCoasting = false
        if nextPlayback != .playing {
            rampStartedAt = nil
            advanceFirstBeat = false
        }
        mode = nextPlayback
        guard nextPlayback == .playing else {
            return
        }
        let shouldAdvanceFirst = advanceFirstBeat
        advanceFirstBeat = false
        clock = Task { [weak self] in
            await self?.run(advanceFirst: shouldAdvanceFirst)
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
        let clampedToken = text.clampedIndex(tokenIndex)
        let rowIndex = SpeedText.rowIndex(forToken: clampedToken, in: rows)
        activeRowIndex = rowIndex
        if rows.indices.contains(rowIndex) {
            frame = rows[rowIndex].range
        } else {
            frame = text.frame(at: clampedToken, words: wordsPerFrame)
        }
        markShown()
    }

    private func showRow(_ rowIndex: Int) {
        guard rows.indices.contains(rowIndex) else {
            return
        }
        activeRowIndex = rowIndex
        frame = rows[rowIndex].range
        markShown()
    }

    private func markShown() {
        guard !frame.isEmpty else {
            return
        }
        furthest = max(furthest ?? startIndex, frame.upperBound - 1)
    }

    private func run(advanceFirst: Bool) async {
        var needsImmediateStep = advanceFirst
        while mode == .playing, let text {
            if needsImmediateStep {
                needsImmediateStep = false
                guard !Task.isCancelled, mode == .playing else {
                    return
                }
                guard !isAtEnd else {
                    enter(.ended)
                    return
                }
                show(frame.upperBound)
            }
            let elapsed = rampStartedAt.map { Date.now.timeIntervalSince($0) }
            let stepSeconds = text.duration(
                of: frame,
                wordsPerMinute: wordsPerMinute,
                pauses: pauseProfile,
                rampElapsed: elapsed
            )
            lastStepDuration = stepSeconds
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
            guard !Task.isCancelled, mode == .paused, !rows.isEmpty else {
                return
            }
            let nextRow = min(max(activeRowIndex + direction, 0), rows.count - 1)
            guard nextRow != activeRowIndex else {
                coastTask = nil
                isCoasting = false
                return
            }
            scrubDirection = direction
            scrubTick &+= 1
            showRow(nextRow)
        }
        coastTask = nil
        isCoasting = false
    }
}

struct SpeedReader: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    let reader: ReaderCoordinator
    let start: ReadingLine
    private let wordsPerMinuteKey: String
    private let orientationKey: String
    @State private var player = SpeedPlayer()
    @State private var press = SpeedPress()
    @State private var holdTask: Task<Void, Never>?
    @State private var bubbleShowsSpeed = false
    @State private var bubbleIdleTask: Task<Void, Never>?
    @State private var bubbleDecayTask: Task<Void, Never>?
    @State private var bubbleAnchor = CGPoint.zero
    @State private var bubbleTilt = 0.0
    @State private var bubbleStretch: CGFloat = 0
    @State private var ribbonPosition = 0.0
    @State private var lastDragSample: (location: CGPoint, time: Date)?
    @State private var lastSavedLine: ReadingLine?
    @State private var stageSize = CGSize.zero
    @AppStorage private var wordsPerMinute: Int
    @AppStorage private var orientationRaw: String
    @AppStorage private var pauseProfileJSON: String
    @AppStorage(ReaderAppearance.fontKey) private var font = ReaderFont.system
    @AppStorage(ReaderAppearance.typeSizeKey) private var typeSize = ReaderAppearance.defaultSize
    @AppStorage(ReaderAppearance.backgroundKey) private var background = ReaderBackground.plain

    init(reader: ReaderCoordinator, start: ReadingLine) {
        self.reader = reader
        self.start = start
        let kind = reader.kind
        let wpmKey = ReaderAppearance.SpeedSetting.wordsPerMinute.key(kind)
        let axisKey = "readerSpeedOrientation.\(kind == .book ? "book" : "article")"
        self.wordsPerMinuteKey = wpmKey
        self.orientationKey = axisKey
        _wordsPerMinute = AppStorage(wrappedValue: 250, wpmKey)
        _orientationRaw = AppStorage(wrappedValue: SpeedOrientation.horizontal.rawValue, axisKey)
        _pauseProfileJSON = AppStorage(wrappedValue: "", ReaderAppearance.SpeedSetting.pauses.key(kind))
    }

    private static let controlStep = 25

    private var orientation: SpeedOrientation {
        get {
            SpeedOrientation(rawValue: orientationRaw) ?? .horizontal
        }
        nonmutating set {
            orientationRaw = newValue.rawValue
            UserDefaults.standard.set(newValue.rawValue, forKey: orientationKey)
        }
    }

    private var orientationBinding: Binding<SpeedOrientation> {
        Binding(
            get: { orientation },
            set: { updated in
                orientation = updated
                player.orientation = updated
                snapRibbonPosition()
            }
        )
    }

    var body: some View {
        let activeBlock = player.token?.block ?? start.piece
        let title = sectionTitle(of: activeBlock)

        NavigationStack {
            VStack(spacing: 0) {
                stage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(ReaderAppearanceModifier())
                controls
                    .padding(.bottom, REEDSpacing.sm)
                chapterProgressBar
                    .padding(.bottom, REEDSpacing.xs)
            }
            .padding(.horizontal, REEDSpacing.gutter)
            .reedCanvasBackground(background.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done", systemImage: "xmark") {
                        apply(press.cancel())
                        persistSpeed(player.wordsPerMinute)
                        saveShown()
                        reader.send(.speedReading(false))
                    }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.primary)
                }

                ToolbarItem(placement: .title) {
                    if reader.document.headings.isEmpty {
                        ReaderHeaderTitle(text: title)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Menu {
                            chapterMenuItems(activeBlock: activeBlock)
                        } label: {
                            ReaderHeaderTitle(text: title)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if !reader.document.headings.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            chapterMenuItems(activeBlock: activeBlock)
                        } label: {
                            ReaderHeaderChevron()
                        }
                    }
                    .sharedBackgroundVisibility(.hidden)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    speedOptionsMenu
                }
            }
        }
        .tint(REEDColor.accent)
        .environment(reader)
        .task {
            #if DEBUG && targetEnvironment(simulator)
            let qaRoute = ProcessInfo.processInfo.environment["REED_UI_QA_ROUTE"] ?? ""
            if qaRoute == "reader-speed-v" {
                orientation = .vertical
            } else if qaRoute == "reader-speed-h" || qaRoute == "reader-speed-bubble" {
                orientation = .horizontal
            }
            #endif
            let initialLine = reader.state.showsLine ? (reader.state.line ?? start) : start
            player.wordsPerMinute = wordsPerMinute
            player.wordsPerFrame = 1
            player.orientation = orientation
            player.pauseProfile = pauseProfile
            await player.load(reader.document, from: initialLine)
            snapRibbonPosition()
        }
        .onChange(of: wordsPerMinute) {
            player.wordsPerMinute = wordsPerMinute
        }
        .onChange(of: orientationRaw) {
            player.orientation = orientation
            snapRibbonPosition()
        }
        .onChange(of: pauseProfileJSON) {
            player.pauseProfile = pauseProfile
        }
        .onChange(of: player.activeRowIndex) {
            guard !press.isScrubbing else {
                return
            }
            let target = Double(player.activeRowIndex)
            if player.isPlaying {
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

    private var speedOptionsMenu: some View {
        Menu("Speed Reading Options", systemImage: "slider.horizontal.3") {
            Picker("Layout", selection: orientationBinding) {
                Label("Horizontal", systemImage: "arrow.left.and.right")
                    .tag(SpeedOrientation.horizontal)
                Label("Vertical", systemImage: "arrow.up.and.down")
                    .tag(SpeedOrientation.vertical)
            }
            .pickerStyle(.palette)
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
        .foregroundStyle(.primary)
    }

    @ViewBuilder
    private func chapterMenuItems(activeBlock: Int) -> some View {
        let activeHeadingPiece = reader.document.heading(before: activeBlock)?.index
        let baseLevel = reader.document.headings.map(\.level).min() ?? 1

        ForEach(reader.document.headings) { heading in
            let indent = String(repeating: "   ", count: max(heading.level - baseLevel, 0))
            let headingTitle = reader.headingTitle(at: heading.piece)
                ?? MarkedMarkdown.plainText(heading.title, baseURL: nil)

            Button {
                apply(press.cancel())
                Task {
                    await player.jump(toHeading: heading.piece, in: reader.document)
                    snapRibbonPosition()
                    saveShown()
                }
            } label: {
                if heading.piece == activeHeadingPiece {
                    Label(indent + headingTitle, systemImage: "checkmark")
                } else {
                    Text(indent + headingTitle)
                }
            }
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
        let wordScale = ReaderAppearance.sizeScale(for: typeSize)
        let wordFont = font.font(.largeTitle, scale: wordScale)
        let itemSpacing: CGFloat = orientation == .horizontal
            ? 20 * wordScale
            : 18 * wordScale
        let fitWidth = max(stageSize.width - REEDSpacing.gutter, 120)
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
                        speedBubble(forcesDigits: showsPreviewBubble)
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

    private func speedBubble(forcesDigits: Bool = false) -> some View {
        let showsDigits = bubbleShowsSpeed || forcesDigits
        return Group {
            if showsDigits {
                Text("\(wordsPerMinute)")
                    .font(.title2.weight(.bold).monospacedDigit())
                    .contentTransition(.numericText(value: Double(wordsPerMinute)))
                    .fixedSize()
            } else {
                Image(systemName: "play.fill")
                    .font(.title3.weight(.semibold))
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, showsDigits ? REEDSpacing.section : REEDSpacing.md)
        .padding(.vertical, REEDSpacing.md)
        .frame(minWidth: 96, minHeight: 70)
        .glassEffect(.regular, in: Capsule())
        .fixedSize()
        .scaleEffect(
            x: 1 + bubbleStretch,
            y: 1 - bubbleStretch * 0.6,
            anchor: .bottom
        )
        .rotationEffect(.degrees(bubbleTilt), anchor: .bottom)
        .animation(REEDMotion.snappy, value: showsDigits)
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
        let targetTilt = SpeedBubblePhysics.tiltAngle(velocityX: velocityX)
        let targetStretch = SpeedBubblePhysics.velocityStretch(velocityX: velocityX)
        withAnimation(SpeedBubblePhysics.followSpring) {
            bubbleAnchor = targetAnchor
        }
        withAnimation(SpeedBubblePhysics.tiltSpring) {
            bubbleTilt = targetTilt
            bubbleStretch = targetStretch
        }
        scheduleBubblePhysicsDecay()
    }

    private func scheduleBubblePhysicsDecay() {
        bubbleDecayTask?.cancel()
        bubbleDecayTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(65))
            guard !Task.isCancelled, press.isHolding else {
                return
            }
            withAnimation(SpeedBubblePhysics.tiltSpring) {
                bubbleTilt = 0
                bubbleStretch = 0
            }
            bubbleDecayTask = nil
        }
    }

    private func resetBubblePhysics() {
        bubbleDecayTask?.cancel()
        bubbleDecayTask = nil
        withAnimation(SpeedBubblePhysics.tiltSpring) {
            bubbleTilt = 0
            bubbleStretch = 0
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
            persistSpeed(updatedSpeed)
            if press.isHolding {
                bubbleShowsSpeed = true
                scheduleBubbleIdleRevert()
            }
        }
        if update.startsPlayback {
            if let location = press.bubbleLocation {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    bubbleAnchor = SpeedBubblePhysics.anchorPoint(for: location, in: stageSize)
                    bubbleTilt = 0
                    bubbleStretch = 0
                }
            }
            bubbleShowsSpeed = false
            bubbleIdleTask?.cancel()
            bubbleIdleTask = nil
            player.play(ramping: true, advanceImmediately: true)
        }
        if update.pausesPlayback {
            bubbleShowsSpeed = false
            bubbleIdleTask?.cancel()
            bubbleIdleTask = nil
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
        UserDefaults.standard.set(clamped, forKey: wordsPerMinuteKey)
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
        HStack(spacing: REEDSpacing.md) {
            Button {
                persistSpeed(wordsPerMinute - Self.controlStep)
            } label: {
                Image(systemName: "minus")
                    .font(.body.weight(.semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonBorderShape(.circle)
            .accessibilityLabel("Slower")
            .disabled(wordsPerMinute <= SpeedPress.speedRange.lowerBound)
            Text("\(wordsPerMinute) wpm")
                .font(REEDTypography.meta.monospacedDigit())
                .contentTransition(.numericText(value: Double(wordsPerMinute)))
                .fixedSize()
            Button {
                persistSpeed(wordsPerMinute + Self.controlStep)
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonBorderShape(.circle)
            .accessibilityLabel("Faster")
            .disabled(wordsPerMinute >= SpeedPress.speedRange.upperBound)
        }
        .frame(maxWidth: .infinity)
        .buttonStyle(.glass)
        .animation(REEDMotion.snappy, value: wordsPerMinute)
    }

    private func sectionTitle(of block: Int) -> String {
        reader.sectionTitle(before: block)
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
            pauses: pauseProfile.json
        )
        guard summary.words > 0 else {
            return
        }
        Task {
            await library.recordReadingMode(summary)
        }
    }
}

private struct SpeedGapAfterKey: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

private struct SpeedRibbonView: View, @preconcurrency Animatable {
    let rows: [SpeedRow]
    let orientation: SpeedOrientation
    var position: Double
    let font: Font
    let itemSpacing: CGFloat
    let maxWordWidth: CGFloat

    var animatableData: Double {
        get {
            position
        }
        set {
            position = newValue
        }
    }

    private var windowRadius: Int {
        orientation == .horizontal ? 9 : 12
    }

    var body: some View {
        let centerIndex = min(max(Int(position.rounded()), 0), max(rows.count - 1, 0))
        let lowerBound = max(0, centerIndex - windowRadius)
        let upperBound = min(rows.count, centerIndex + windowRadius + 1)

        SpeedRibbonLayout(
            orientation: orientation,
            position: position,
            windowStart: lowerBound,
            itemSpacing: itemSpacing,
            maxWordWidth: maxWordWidth
        ) {
            ForEach(lowerBound..<upperBound, id: \.self) { index in
                let row = rows[index]
                let distance = abs(Double(index) - position)
                let extraGap: CGFloat = if orientation == .vertical && row.pause == .paragraph {
                    itemSpacing * 0.9
                } else if orientation == .horizontal && row.pause == .paragraph {
                    itemSpacing * 0.8
                } else {
                    0
                }
                RibbonWord(
                    text: row.text,
                    font: font,
                    distance: distance
                )
                .layoutValue(key: SpeedGapAfterKey.self, value: extraGap)
            }
        }
    }
}

private struct RibbonWord: View {
    let text: String
    let font: Font
    let distance: Double

    var body: some View {
        let emphasis = max(0, 1 - distance)
        let inkOpacity = if emphasis > 0 {
            REEDColor.ribbonNeighborOpacity
                + (REEDColor.ribbonActiveOpacity - REEDColor.ribbonNeighborOpacity) * emphasis
        } else {
            max(
                REEDColor.ribbonMinOpacity,
                REEDColor.ribbonNeighborOpacity - (distance - 1) * REEDColor.ribbonFalloffStep
            )
        }

        wordText(emphasis: emphasis)
            .font(font.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.35)
            .opacity(inkOpacity)
    }

    private func wordText(emphasis: Double) -> Text {
        guard emphasis > 0.35 else {
            return Text(text)
                .foregroundStyle(.primary)
        }
        let characters = Array(text)
        let pivot = SpeedText.pivot(of: text)
        let prefix = String(characters.prefix(pivot))
        let pivotCharacter = characters.indices.contains(pivot) ? String(characters[pivot]) : ""
        let suffix = characters.indices.contains(pivot) ? String(characters.dropFirst(pivot + 1)) : ""
        let prefixText = Text(prefix).foregroundStyle(.primary)
        let pivotText = Text(pivotCharacter)
            .fontWeight(.bold)
            .foregroundStyle(emphasis > 0.55 ? REEDColor.accent : .primary)
        let suffixText = Text(suffix).foregroundStyle(.primary)
        return prefixText + pivotText + suffixText
    }
}

private struct SpeedRibbonLayout: Layout {
    let orientation: SpeedOrientation
    let position: Double
    let windowStart: Int
    let itemSpacing: CGFloat
    let maxWordWidth: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        CGSize(
            width: proposal.width ?? maxWordWidth,
            height: proposal.height ?? 160
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard !subviews.isEmpty else {
            return
        }
        let naturalSizes = subviews.map { subview in
            subview.sizeThatFits(.unspecified)
        }
        let fittedSizes = zip(subviews, naturalSizes).map { subview, size in
            if size.width > maxWordWidth {
                return subview.sizeThatFits(ProposedViewSize(width: maxWordWidth, height: nil))
            }
            return size
        }
        var centers = Array(repeating: CGFloat(0), count: subviews.count)
        for index in 1..<subviews.count {
            let previousExtent = primaryExtent(fittedSizes[index - 1])
            let currentExtent = primaryExtent(fittedSizes[index])
            let gap = itemSpacing + subviews[index - 1][SpeedGapAfterKey.self]
            centers[index] = centers[index - 1] + previousExtent / 2 + gap + currentExtent / 2
        }

        let localPosition = position - Double(windowStart)
        let focusCenter = interpolatedCenter(
            at: localPosition,
            centers: centers,
            averageStep: averageStep(for: fittedSizes)
        )

        for index in subviews.indices {
            let axisOffset = centers[index] - focusCenter
            let size = fittedSizes[index]
            switch orientation {
            case .horizontal:
                subviews[index].place(
                    at: CGPoint(x: bounds.midX + axisOffset, y: bounds.midY),
                    anchor: .center,
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
            case .vertical:
                subviews[index].place(
                    at: CGPoint(x: bounds.minX, y: bounds.midY + axisOffset),
                    anchor: .leading,
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
            }
        }
    }

    private func primaryExtent(_ size: CGSize) -> CGFloat {
        switch orientation {
        case .horizontal:
            return size.width
        case .vertical:
            return size.height
        }
    }

    private func averageStep(for sizes: [CGSize]) -> CGFloat {
        guard !sizes.isEmpty else {
            return 48
        }
        let total = sizes.reduce(CGFloat(0)) { $0 + primaryExtent($1) }
        return (total / CGFloat(sizes.count)) + itemSpacing
    }

    private func interpolatedCenter(
        at localPosition: Double,
        centers: [CGFloat],
        averageStep: CGFloat
    ) -> CGFloat {
        let lastIndex = centers.count - 1
        if localPosition <= 0 {
            return centers[0] + CGFloat(localPosition) * averageStep
        }
        if localPosition >= Double(lastIndex) {
            return centers[lastIndex] + CGFloat(localPosition - Double(lastIndex)) * averageStep
        }
        let lowerIndex = Int(floor(localPosition))
        let upperIndex = min(lowerIndex + 1, lastIndex)
        let fraction = CGFloat(localPosition - Double(lowerIndex))
        return centers[lowerIndex] + (centers[upperIndex] - centers[lowerIndex]) * fraction
    }
}

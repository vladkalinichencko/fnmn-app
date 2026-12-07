import REEDCore
import SwiftUI

enum SpeedPlayback: Equatable {
    case loading
    case paused
    case playing
    case ended
}

@MainActor @Observable
final class SpeedPlayer {
    private(set) var text: SpeedText?
    private(set) var frame = 0..<0
    private(set) var mode = SpeedPlayback.loading
    private(set) var furthest: Int?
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
    private(set) var backs = 0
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
            SpeedText(document: document, from: start)
        }.value
        text = loadedText
        frame = loadedText.frame(at: 0, words: wordsPerFrame)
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
        guard let text, let furthest else {
            return nil
        }
        return ReadingLine(piece: text.tokens[furthest].block, fraction: text.tokens[furthest].share)
    }

    func toggle() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard mode != .playing, token != nil else {
            return
        }
        markShown()
        enter(.playing)
    }

    func pause() {
        guard mode == .playing else {
            return
        }
        enter(.paused)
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
        let shownTokenCount = (furthest ?? -1) + 1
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
        pause()
        show(tokenIndex)
        if wasPlaying {
            play()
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
        furthest = max(furthest ?? 0, frame.upperBound - 1)
    }

    private func run() async {
        while mode == .playing, let text {
            let stepSeconds = text.duration(of: frame, wordsPerMinute: wordsPerMinute, pauses: pauseProfile)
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
}

struct SpeedReader: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    let reader: ReaderCoordinator
    let start: ReadingLine
    @State private var player = SpeedPlayer()
    @AppStorage private var wordsPerMinute: Int
    @AppStorage private var wordsPerFrame: Int
    @AppStorage private var pauseProfileJSON: String
    @AppStorage(ReaderAppearance.fontKey) private var font = ReaderFont.system
    @AppStorage(ReaderAppearance.backgroundKey) private var background = ReaderBackground.plain

    init(reader: ReaderCoordinator, start: ReadingLine) {
        self.reader = reader
        self.start = start
        let kind = reader.kind
        _wordsPerMinute = AppStorage(wrappedValue: 250, ReaderAppearance.SpeedSetting.wordsPerMinute.key(kind))
        _wordsPerFrame = AppStorage(wrappedValue: 1, ReaderAppearance.SpeedSetting.wordsPerFrame.key(kind))
        _pauseProfileJSON = AppStorage(wrappedValue: "", ReaderAppearance.SpeedSetting.pauses.key(kind))
    }

    private static let speeds = 150...600
    private static let stepAnimation = Animation.easeOut(duration: 0.15)

    var body: some View {
        VStack(spacing: 0) {
            bar
            progress
                .padding(.top, 12)
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(ReaderAppearanceModifier())
            controls
                .padding(.bottom, 8)
        }
        .padding(.horizontal, Tokens.gutter)
        .background(background.canvas)
        .tint(Tokens.accent)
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
            player.pause()
            saveShown()
            if scenePhase == .background {
                recordSummary()
            }
        }
        .onDisappear {
            player.pause()
            recordSummary()
        }
    }

    private var bar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack {
                Button("Done") {
                    player.pause()
                    saveShown()
                    reader.send(.speedReading(false))
                }
                .buttonStyle(.glass)
                Spacer()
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
        .padding(.top, 8)
    }

    private var pauseProfile: SpeedPauseProfile {
        SpeedPauseProfile(json: pauseProfileJSON)
    }

    private func set(_ level: SpeedPauseLevel, for kind: SpeedPauseKind) {
        var updatedProfile = pauseProfile
        updatedProfile.set(level, for: kind)
        pauseProfileJSON = updatedProfile.json
    }

    private var progress: some View {
        let activeToken = player.token
        let blockCount = max(reader.document.blocks.count, 1)
        let progressShare = activeToken.map { (Double($0.block) + $0.share) / Double(blockCount) } ?? 0

        return VStack(alignment: .leading, spacing: 8) {
            ReaderProgressBar(share: progressShare)
            Text(sectionTitle(of: activeToken?.block ?? start.piece))
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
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
            Loading()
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

        return PivotWord(
            text: displayedWords,
            before: adjacentWordText(previousToken),
            after: adjacentWordText(nextToken)
        )
        .font(font.font(.largeTitle))
        .id(frame.lowerBound)
        .transition(.opacity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(touch)
        .accessibilityElement()
        .accessibilityLabel(displayedWords)
        .accessibilityHint("Tap to play or pause")
        .accessibilityAction { player.toggle() }
    }

    private var touch: some Gesture {
        DragGesture(minimumDistance: 0)
            .onEnded { dragValue in
                let horizontalDrag = dragValue.translation.width
                let verticalDrag = dragValue.translation.height

                if abs(horizontalDrag) > 50, abs(horizontalDrag) > abs(verticalDrag) {
                    withAnimation(Self.stepAnimation) {
                        horizontalDrag > 0 ? player.sentenceBack() : player.sentenceForward()
                    }
                } else if abs(horizontalDrag) < 12, abs(verticalDrag) < 12 {
                    player.toggle()
                }
            }
    }

    private var controls: some View {
        VStack(spacing: 14) {
            HStack {
                transport("backward.fill", "Previous Word") {
                    withAnimation(Self.stepAnimation) { player.wordBack() }
                }
                .disabled(!player.canStepBackward)
                Button(centerTitle, systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() }
                    .font(.largeTitle)
                    .frame(width: 84, height: 84)
                    .contentTransition(.symbolEffect(.replace))
                    .glassEffect(.regular.interactive(), in: Circle())
                    .disabled(player.token == nil)
                transport("forward.fill", "Next Word") {
                    withAnimation(Self.stepAnimation) { player.wordForward() }
                }
                .disabled(!player.canStepForward)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            HStack {
                Button("Slower", systemImage: "minus") { wordsPerMinute = max(wordsPerMinute - 25, Self.speeds.lowerBound) }
                    .disabled(wordsPerMinute <= Self.speeds.lowerBound)
                Text("\(wordsPerMinute) wpm")
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(wordsPerMinute)))
                    .frame(minWidth: 80)
                Button("Faster", systemImage: "plus") { wordsPerMinute = min(wordsPerMinute + 25, Self.speeds.upperBound) }
                    .disabled(wordsPerMinute >= Self.speeds.upperBound)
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
            .animation(.snappy, value: wordsPerMinute)
        }
    }

    private func transport(_ systemImage: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .font(.title2)
            .frame(width: 72, height: 72)
            .glassEffect(.regular.interactive(), in: Circle())
    }

    private var centerTitle: String {
        player.isPlaying ? "Pause" : "Play"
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

struct ReaderProgressBar: View {
    let share: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.25))
                Capsule().fill(Tokens.accent)
                    .frame(width: geometry.size.width * min(max(share, 0), 1))
            }
        }
        .frame(height: 3)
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
                .foregroundStyle(Tokens.accent)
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

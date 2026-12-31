#if SCROLL_BENCH
import Foundation
import os
import QuartzCore
import SwiftUI
import UIKit

@MainActor
final class ScrollBenchRunner {
    struct PhaseResult: Codable {
        let name: String
        let velocityPointsPerSecond: Double
        let startOffset: Double
        let endOffset: Double
        let durationSeconds: Double
        let frameCount: Int
        let avgFPS: Double
        let p50Ms: Double
        let p95Ms: Double
        let p99Ms: Double
        let maxMs: Double
        let framesOver8ms: Int
        let framesOver16ms: Int
        let framesOver33ms: Int
        let hitchMsPerSecond: Double
        let worstFrames: [FrameSpike]
    }

    struct FrameSpike: Codable {
        let offsetY: Double
        let deltaMs: Double
        let displayGapMs: Double
    }

    struct Report: Codable {
        let mode: String
        let scrollViewClass: String
        let windowWidth: Double
        let windowHeight: Double
        let contentWidth: Double
        let contentHeight: Double
        let displayScale: Double
        let maxFPS: Int
        let expectedFrameMs: Double
        let phases: [PhaseResult]
    }

    private struct PhaseSpec {
        let name: String
        let targetVelocity: Double
        let down: Bool
        let settleSeconds: Double
        let timedDuration: Double?
    }

    private static let signposter = OSSignposter(subsystem: "local.reed.reader", category: "ScrollBench")
    private static let logger = Logger(subsystem: "local.reed.reader", category: "ScrollBench")
    private static var activeRunner: ScrollBenchRunner?

    private let outputURL: URL
    private let mode: String
    private var phases: [PhaseSpec] = []
    private var phaseIndex = 0
    private var results: [PhaseResult] = []
    private var scrollView: UIScrollView?
    private var displayLink: CADisplayLink?
    private var phaseInterval: OSSignpostIntervalState?
    private var currentOffset = 0.0
    private var startOffset = 0.0
    private var minOffset = 0.0
    private var maxOffset = 0.0
    private var expectedFrameMs = 8.333
    private var maxFPS = 120
    private var phaseStartTime = 0.0
    private var lastWallTime = 0.0
    private var lastDisplayTimestamp = 0.0
    private var frameDeltas: [Double] = []
    private var frameSpikes: [FrameSpike] = []
    private var hitchTotalMs = 0.0
    private var onSheetOpenComplete: (() -> Void)?

    private init(outputURL: URL, mode: String) {
        self.outputURL = outputURL
        self.mode = mode
        self.phases = [
            PhaseSpec(name: "cold-down", targetVelocity: 1400, down: true, settleSeconds: 0.4, timedDuration: nil),
            PhaseSpec(name: "warm-up", targetVelocity: 1400, down: false, settleSeconds: 0.4, timedDuration: nil),
            PhaseSpec(name: "warm-down", targetVelocity: 1400, down: true, settleSeconds: 0.4, timedDuration: nil),
            PhaseSpec(name: "flick-up", targetVelocity: 3600, down: false, settleSeconds: 0.4, timedDuration: nil),
            PhaseSpec(name: "flick-down", targetVelocity: 3600, down: true, settleSeconds: 0.2, timedDuration: nil),
        ]
    }

    static func startIfRequested(
        library: LibraryModel,
        navigation: WindowNavigation,
        dialogs: LibraryDialogs
    ) {
        let env = ProcessInfo.processInfo.environment
        guard let outputPath = env["REED_SCROLL_BENCH_OUT"], !outputPath.isEmpty else {
            return
        }
        guard activeRunner == nil else {
            return
        }
        let resolvedURL: URL
        if outputPath == "documents" {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            resolvedURL = docs.appending(path: "scroll-bench.json")
        } else {
            resolvedURL = URL(fileURLWithPath: outputPath)
        }
        let mode = env["REED_SCROLL_BENCH_MODE"] ?? "library"
        let settleSeconds = Double(env["REED_SCROLL_BENCH_SETTLE"] ?? "") ?? 1.5
        let runner = ScrollBenchRunner(outputURL: resolvedURL, mode: mode)
        activeRunner = runner

        Task { @MainActor in
            await runner.prepareAndRun(
                library: library,
                navigation: navigation,
                dialogs: dialogs,
                settleSeconds: settleSeconds
            )
        }
    }

    private func prepareAndRun(
        library: LibraryModel,
        navigation: WindowNavigation,
        dialogs: LibraryDialogs,
        settleSeconds: Double
    ) async {
        for _ in 0 ..< 120 {
            if library.phase == .ready {
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }

        if mode == "album-picker" {
            await runAlbumPickerBench(library: library, navigation: navigation, dialogs: dialogs, settleSeconds: settleSeconds)
            return
        }

        if mode.hasPrefix("album:") {
            let albumName = String(mode.dropFirst("album:".count))
            navigation.tab = .library
            navigation.library = [.album(albumName)]
        } else if mode == "largest-album" {
            if let largest = library.queries.albumSummaries.max(by: { $0.count < $1.count }) {
                navigation.tab = .library
                navigation.library = [.album(largest.name)]
            }
        } else {
            navigation.tab = .library
            navigation.library = []
        }

        try? await Task.sleep(for: .milliseconds(Int(settleSeconds * 1000)))

        guard let found = findMainScrollView(preferPresentedSheet: false) else {
            writeError("Could not find a scrollable UIScrollView")
            finishAndExit()
            return
        }
        configureAndStart(scrollView: found)
    }

    private func runAlbumPickerBench(
        library: LibraryModel,
        navigation: WindowNavigation,
        dialogs: LibraryDialogs,
        settleSeconds: Double
    ) async {
        navigation.tab = .library
        navigation.library = []
        try? await Task.sleep(for: .milliseconds(Int(settleSeconds * 1000)))

        let targetScreen = activeWindow()?.windowScene?.screen ?? UIScreen.main
        maxFPS = max(targetScreen.maximumFramesPerSecond, 60)
        expectedFrameMs = 1000.0 / Double(maxFPS)

        let sampleItemIDs = Array(library.queries.items.prefix(1).map(\.id))
        guard !sampleItemIDs.isEmpty else {
            writeError("No library items available to open AlbumPicker")
            finishAndExit()
            return
        }

        await measureTransition(name: "open-sheet", duration: 0.9, screen: targetScreen) {
            dialogs.send(.pickAlbum(itemIDs: sampleItemIDs))
        }
        try? await Task.sleep(for: .milliseconds(400))

        guard let sheetScroll = findMainScrollView(preferPresentedSheet: true) else {
            writeError("Could not find AlbumPicker scrollable UIScrollView")
            finishAndExit()
            return
        }
        configureAndStart(scrollView: sheetScroll)
    }

    private func measureTransition(
        name: String,
        duration: Double,
        screen: UIScreen,
        trigger: () -> Void
    ) async {
        await withCheckedContinuation { continuation in
            frameDeltas.removeAll(keepingCapacity: true)
            frameSpikes.removeAll(keepingCapacity: true)
            hitchTotalMs = 0
            let now = CACurrentMediaTime()
            phaseStartTime = now
            lastWallTime = now
            lastDisplayTimestamp = 0
            phaseInterval = Self.signposter.beginInterval("ScrollPhase", "\(name, privacy: .public)")

            let spec = PhaseSpec(name: name, targetVelocity: 0, down: true, settleSeconds: 0, timedDuration: duration)
            phases.insert(spec, at: phaseIndex)
            onSheetOpenComplete = { [weak self] in
                self?.onSheetOpenComplete = nil
                continuation.resume()
            }

            let link = screen.displayLink(withTarget: self, selector: #selector(handleTransitionTick(_:)))
            link?.preferredFrameRateRange = CAFrameRateRange(
                minimum: Float(maxFPS),
                maximum: Float(maxFPS),
                preferred: Float(maxFPS)
            )
            link?.add(to: .main, forMode: .common)
            self.displayLink = link
            trigger()
        }
    }

    @objc private func handleTransitionTick(_ link: CADisplayLink) {
        let spec = phases[phaseIndex]
        let now = CACurrentMediaTime()
        let dtWallMs = (now - lastWallTime) * 1000.0
        lastWallTime = now

        let displayGapMs: Double
        if lastDisplayTimestamp > 0 {
            displayGapMs = (link.timestamp - lastDisplayTimestamp) * 1000.0
        } else {
            displayGapMs = expectedFrameMs
        }
        lastDisplayTimestamp = link.timestamp

        recordFrame(phaseName: spec.name, dtWallMs: dtWallMs, displayGapMs: displayGapMs, offsetY: 0)

        let targetDuration = spec.timedDuration ?? 0.9
        if (now - phaseStartTime) >= targetDuration {
            displayLink?.invalidate()
            displayLink = nil
            if let phaseInterval {
                Self.signposter.endInterval("ScrollPhase", phaseInterval)
                self.phaseInterval = nil
            }
            recordPhaseResult(spec: spec, duration: now - phaseStartTime, endOffset: 0)
            phaseIndex += 1
            onSheetOpenComplete?()
        }
    }

    private func configureAndStart(scrollView found: UIScrollView) {
        self.scrollView = found
        let windowScreen = found.window?.windowScene?.screen ?? UIScreen.main
        maxFPS = max(windowScreen.maximumFramesPerSecond, 60)
        expectedFrameMs = 1000.0 / Double(maxFPS)

        let topInset = Double(found.adjustedContentInset.top)
        let bottomInset = Double(found.adjustedContentInset.bottom)
        minOffset = -topInset
        maxOffset = max(minOffset, Double(found.contentSize.height) - Double(found.bounds.height) + bottomInset)

        found.setContentOffset(CGPoint(x: 0, y: minOffset), animated: false)
        found.layoutIfNeeded()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            self.startNextPhase()
        }
    }

    private func startNextPhase() {
        guard phaseIndex < phases.count, let scrollView else {
            finish()
            return
        }
        let spec = phases[phaseIndex]
        let topInset = Double(scrollView.adjustedContentInset.top)
        let bottomInset = Double(scrollView.adjustedContentInset.bottom)
        minOffset = -topInset
        maxOffset = max(minOffset, Double(scrollView.contentSize.height) - Double(scrollView.bounds.height) + bottomInset)

        startOffset = spec.down ? minOffset : maxOffset
        currentOffset = startOffset
        scrollView.setContentOffset(CGPoint(x: 0, y: startOffset), animated: false)
        scrollView.layoutIfNeeded()

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(spec.settleSeconds * 1000)))
            self.beginDisplayLink(for: spec)
        }
    }

    private func beginDisplayLink(for spec: PhaseSpec) {
        guard let scrollView else {
            finish()
            return
        }
        frameDeltas.removeAll(keepingCapacity: true)
        frameSpikes.removeAll(keepingCapacity: true)
        hitchTotalMs = 0
        let now = CACurrentMediaTime()
        phaseStartTime = now
        lastWallTime = now
        lastDisplayTimestamp = 0
        phaseInterval = Self.signposter.beginInterval("ScrollPhase", "\(spec.name, privacy: .public)")

        let screen = scrollView.window?.windowScene?.screen ?? UIScreen.main
        let link = screen.displayLink(withTarget: self, selector: #selector(handleTick(_:)))
        link?.preferredFrameRateRange = CAFrameRateRange(
            minimum: Float(maxFPS),
            maximum: Float(maxFPS),
            preferred: Float(maxFPS)
        )
        link?.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    private func recordFrame(phaseName: String, dtWallMs: Double, displayGapMs: Double, offsetY: Double) {
        let effectiveDeltaMs = max(dtWallMs, displayGapMs)
        if !frameDeltas.isEmpty || effectiveDeltaMs < 200 {
            frameDeltas.append(dtWallMs)
            let hitchThreshold = expectedFrameMs * 1.5
            if dtWallMs > hitchThreshold {
                hitchTotalMs += (dtWallMs - expectedFrameMs)
                frameSpikes.append(
                    FrameSpike(
                        offsetY: offsetY,
                        deltaMs: dtWallMs,
                        displayGapMs: displayGapMs
                    )
                )
            }
            if dtWallMs > 16.67 {
                let offsetInt = Int(offsetY)
                let deltaInt = Int(dtWallMs)
                Self.signposter.emitEvent("Hitch", "\(phaseName, privacy: .public) y=\(offsetInt) dt=\(deltaInt)ms")
            }
        }
    }

    @objc private func handleTick(_ link: CADisplayLink) {
        guard let scrollView else {
            return
        }
        let spec = phases[phaseIndex]
        let now = CACurrentMediaTime()
        let dtWallMs = (now - lastWallTime) * 1000.0
        lastWallTime = now

        let displayGapMs: Double
        if lastDisplayTimestamp > 0 {
            displayGapMs = (link.timestamp - lastDisplayTimestamp) * 1000.0
        } else {
            displayGapMs = expectedFrameMs
        }
        lastDisplayTimestamp = link.timestamp

        recordFrame(phaseName: spec.name, dtWallMs: dtWallMs, displayGapMs: displayGapMs, offsetY: currentOffset)

        let stepSeconds = min(max(dtWallMs / 1000.0, 1.0 / Double(maxFPS)), 0.05)
        let direction = spec.down ? 1.0 : -1.0
        let updatedMax = max(minOffset, Double(scrollView.contentSize.height) - Double(scrollView.bounds.height) + Double(scrollView.adjustedContentInset.bottom))
        if updatedMax > maxOffset {
            maxOffset = updatedMax
        }
        let targetEnd = spec.down ? maxOffset : minOffset
        let nextOffset = currentOffset + direction * spec.targetVelocity * stepSeconds
        let reachedEnd = spec.down ? nextOffset >= targetEnd : nextOffset <= targetEnd
        currentOffset = reachedEnd ? targetEnd : nextOffset
        scrollView.setContentOffset(CGPoint(x: 0, y: currentOffset), animated: false)

        if reachedEnd || (now - phaseStartTime) > 15.0 {
            endCurrentPhase(spec: spec, duration: now - phaseStartTime, endOffset: currentOffset)
        }
    }

    private func recordPhaseResult(spec: PhaseSpec, duration: Double, endOffset: Double) {
        let sorted = frameDeltas.sorted()
        let count = sorted.count
        let avgFPS = duration > 0 ? Double(count) / duration : 0
        let p50 = percentile(sorted, 0.50)
        let p95 = percentile(sorted, 0.95)
        let p99 = percentile(sorted, 0.99)
        let maxMs = sorted.last ?? 0
        let over8 = sorted.filter { $0 > 8.5 }.count
        let over16 = sorted.filter { $0 > 16.67 }.count
        let over33 = sorted.filter { $0 > 33.33 }.count
        let hitchPerSec = duration > 0 ? hitchTotalMs / duration : 0
        let worst = Array(frameSpikes.sorted { $0.deltaMs > $1.deltaMs }.prefix(8))

        results.append(
            PhaseResult(
                name: spec.name,
                velocityPointsPerSecond: spec.targetVelocity,
                startOffset: startOffset,
                endOffset: endOffset,
                durationSeconds: duration,
                frameCount: count,
                avgFPS: avgFPS,
                p50Ms: p50,
                p95Ms: p95,
                p99Ms: p99,
                maxMs: maxMs,
                framesOver8ms: over8,
                framesOver16ms: over16,
                framesOver33ms: over33,
                hitchMsPerSecond: hitchPerSec,
                worstFrames: worst
            )
        )
    }

    private func endCurrentPhase(spec: PhaseSpec, duration: Double, endOffset: Double) {
        displayLink?.invalidate()
        displayLink = nil
        if let phaseInterval {
            Self.signposter.endInterval("ScrollPhase", phaseInterval)
            self.phaseInterval = nil
        }

        recordPhaseResult(spec: spec, duration: duration, endOffset: endOffset)
        phaseIndex += 1
        startNextPhase()
    }

    private func finish() {
        let window = scrollView?.window ?? activeWindow()
        let report = Report(
            mode: mode,
            scrollViewClass: scrollView.map { String(describing: type(of: $0)) } ?? "none",
            windowWidth: Double(window?.bounds.width ?? 0),
            windowHeight: Double(window?.bounds.height ?? 0),
            contentWidth: Double(scrollView?.contentSize.width ?? 0),
            contentHeight: Double(scrollView?.contentSize.height ?? 0),
            displayScale: Double(window?.windowScene?.screen.scale ?? UIScreen.main.scale),
            maxFPS: maxFPS,
            expectedFrameMs: expectedFrameMs,
            phases: results
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) {
            try? FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: outputURL, options: .atomic)
        }
        for phase in results {
            let line = String(
                format: "BENCH %-11s fps=%5.1f p50=%5.1fms p95=%5.1fms p99=%5.1fms max=%5.1fms >8ms=%3d >16ms=%3d >33ms=%2d hitch=%.1fms/s",
                (phase.name as NSString).utf8String ?? "",
                phase.avgFPS,
                phase.p50Ms,
                phase.p95Ms,
                phase.p99Ms,
                phase.maxMs,
                phase.framesOver8ms,
                phase.framesOver16ms,
                phase.framesOver33ms,
                phase.hitchMsPerSecond
            )
            print(line)
            Self.logger.notice("\(line, privacy: .public)")
        }
        fflush(stdout)
        finishAndExit()
    }

    private func finishAndExit() {
        Self.activeRunner = nil
        exit(0)
    }

    private func writeError(_ message: String) {
        Self.logger.error("BENCH ERROR: \(message, privacy: .public)")
        print("BENCH ERROR: \(message)")
        try? FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? message.data(using: .utf8)?.write(to: outputURL)
    }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else {
            return 0
        }
        let index = min(max(Int((Double(sorted.count - 1) * p).rounded()), 0), sorted.count - 1)
        return sorted[index]
    }

    private func activeWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { !$0.isHidden }
    }

    private func findMainScrollView(preferPresentedSheet: Bool) -> UIScrollView? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { !$0.isHidden }

        if preferPresentedSheet {
            for window in windows {
                if var top = window.rootViewController {
                    while let presented = top.presentedViewController {
                        top = presented
                    }
                    if top !== window.rootViewController,
                       let sheetScroll = bestScrollView(in: top.view) {
                        return sheetScroll
                    }
                }
            }
        }

        var best: UIScrollView?
        var bestScore = 0.0
        for window in windows {
            collectScrollViews(in: window) { candidate in
                let overflow = Double(candidate.contentSize.height - candidate.bounds.height)
                guard overflow > 50, candidate.bounds.width > 200, candidate.bounds.height > 200 else {
                    return
                }
                let area = Double(candidate.bounds.width * candidate.bounds.height)
                let score = area + overflow * 10
                if score > bestScore {
                    bestScore = score
                    best = candidate
                }
            }
        }
        return best
    }

    private func bestScrollView(in root: UIView) -> UIScrollView? {
        var best: UIScrollView?
        var bestScore = 0.0
        collectScrollViews(in: root) { candidate in
            let overflow = Double(candidate.contentSize.height - candidate.bounds.height)
            guard candidate.bounds.width > 150, candidate.bounds.height > 150 else {
                return
            }
            let area = Double(candidate.bounds.width * candidate.bounds.height)
            let score = area + max(overflow, 0) * 10
            if score > bestScore {
                bestScore = score
                best = candidate
            }
        }
        return best
    }

    private func collectScrollViews(in view: UIView, visit: (UIScrollView) -> Void) {
        if let scrollView = view as? UIScrollView {
            visit(scrollView)
        }
        for subview in view.subviews where !subview.isHidden && subview.alpha > 0.01 {
            collectScrollViews(in: subview, visit: visit)
        }
    }
}
#endif

import CoreGraphics
import Foundation
import ImageIO
import REEDDesignSystem
import SwiftUI
import UniformTypeIdentifiers

#if canImport(AppKit)
import AppKit
#endif

struct SnapshotDiffResult {
    let passed: Bool
    let mismatchedPixels: Int
    let totalPixels: Int
    let diffImage: CGImage?

    var mismatchRatio: Double {
        guard totalPixels > 0 else {
            return 0
        }
        return Double(mismatchedPixels) / Double(totalPixels)
    }
}

enum SnapshotStatus: String {
    case pass
    case recorded
    case diff
}

struct SnapshotReportEntry {
    let key: String
    let title: String
    let category: String
    let variantLabel: String
    let status: SnapshotStatus
    let mismatchPercent: Double
    let actualFile: String
    let baselineFile: String?
    let diffFile: String?
}

enum SnapshotEngine {
    static var reportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/REED/design-diffs", isDirectory: true)
    }

    static var shouldRecord: Bool {
        ProcessInfo.processInfo.environment["REED_RECORD_SNAPSHOTS"] == "1"
    }

    @MainActor
    static func render(
        story: REEDStory,
        theme: REEDStoryTheme,
        dynamicTypeSize: DynamicTypeSize = .large
    ) -> CGImage? {
        #if canImport(AppKit)
        _ = NSApplication.shared
        #endif
        let wrapped = story.makeView()
            .frame(width: story.width.points)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.colorScheme, theme.colorScheme)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
        let renderer = ImageRenderer(content: wrapped)
        renderer.scale = 2.0
        return renderer.cgImage
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw SnapshotError.encodeFailed(url.path)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw SnapshotError.encodeFailed(url.path)
        }
    }

    static func readPNG(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func compare(
        actual: CGImage,
        baseline: CGImage,
        channelTolerance: UInt8 = 2,
        maxMismatchRatio: Double = 0.0005
    ) -> SnapshotDiffResult {
        let width = max(actual.width, baseline.width)
        let height = max(actual.height, baseline.height)
        let totalPixels = width * height
        guard let actualBytes = rgbaBytes(from: actual, width: width, height: height),
              let baselineBytes = rgbaBytes(from: baseline, width: width, height: height) else {
            return SnapshotDiffResult(passed: false, mismatchedPixels: totalPixels, totalPixels: totalPixels, diffImage: nil)
        }

        var diffBytes = [UInt8](repeating: 0, count: width * height * 4)
        var mismatched = 0

        for pixelIndex in 0 ..< totalPixels {
            let offset = pixelIndex * 4
            let dr = abs(Int(actualBytes[offset]) - Int(baselineBytes[offset]))
            let dg = abs(Int(actualBytes[offset + 1]) - Int(baselineBytes[offset + 1]))
            let db = abs(Int(actualBytes[offset + 2]) - Int(baselineBytes[offset + 2]))
            let da = abs(Int(actualBytes[offset + 3]) - Int(baselineBytes[offset + 3]))

            if dr > Int(channelTolerance)
                || dg > Int(channelTolerance)
                || db > Int(channelTolerance)
                || da > Int(channelTolerance) {
                mismatched += 1
                diffBytes[offset] = 255
                diffBytes[offset + 1] = 36
                diffBytes[offset + 2] = 120
                diffBytes[offset + 3] = 255
            } else {
                diffBytes[offset] = actualBytes[offset] / 3
                diffBytes[offset + 1] = actualBytes[offset + 1] / 3
                diffBytes[offset + 2] = actualBytes[offset + 2] / 3
                diffBytes[offset + 3] = 255
            }
        }

        let sameDimensions = actual.width == baseline.width && actual.height == baseline.height
        let ratio = totalPixels > 0 ? Double(mismatched) / Double(totalPixels) : 0
        let passed = sameDimensions && ratio <= maxMismatchRatio
        let diffImage = passed ? nil : makeImage(from: diffBytes, width: width, height: height)

        return SnapshotDiffResult(
            passed: passed,
            mismatchedPixels: mismatched,
            totalPixels: totalPixels,
            diffImage: diffImage
        )
    }

    static func writeChromaticReport(entries: [SnapshotReportEntry]) throws -> URL {
        let root = reportDirectory
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let htmlURL = root.appendingPathComponent("index.html")

        let passCount = entries.filter { $0.status == .pass }.count
        let recordedCount = entries.filter { $0.status == .recorded }.count
        let diffCount = entries.filter { $0.status == .diff }.count

        var cardsHTML = ""
        for entry in entries {
            let badgeClass = entry.status.rawValue
            let statusLabel = entry.status.rawValue.uppercased()
            let mismatchText = entry.status == .diff
                ? String(format: " (%.2f%% diff)", entry.mismatchPercent)
                : ""
            var panes = """
                <figure>
                    <figcaption>Current</figcaption>
                    <img src="images/\(entry.actualFile)" alt="\(entry.title) current">
                </figure>
            """
            if let baselineFile = entry.baselineFile, entry.status == .diff {
                panes = """
                    <figure>
                        <figcaption>Baseline</figcaption>
                        <img src="images/\(baselineFile)" alt="\(entry.title) baseline">
                    </figure>
                """ + panes
            }
            if let diffFile = entry.diffFile {
                panes += """
                    <figure>
                        <figcaption>Pixel Diff</figcaption>
                        <img src="images/\(diffFile)" alt="\(entry.title) diff">
                    </figure>
                """
            }
            cardsHTML += """
            <section class="story" data-category="\(entry.category)" data-status="\(entry.status.rawValue)">
                <header>
                    <div>
                        <span class="cat">\(entry.category)</span>
                        <h2>\(entry.title)</h2>
                        <span class="variant">\(entry.variantLabel)</span>
                    </div>
                    <span class="badge \(badgeClass)">\(statusLabel)\(mismatchText)</span>
                </header>
                <div class="panes">\(panes)</div>
            </section>
            """
        }

        let html = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>REED Design System — Storybook &amp; Visual Diffs</title>
        <style>
            :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, sans-serif; }
            body { margin: 0; padding: 24px; background: Canvas; color: CanvasText; }
            .top { display: flex; flex-wrap: wrap; gap: 12px; align-items: baseline; justify-content: space-between; margin-bottom: 24px; border-bottom: 1px solid color-mix(in srgb, CanvasText 12%, transparent); padding-bottom: 16px; }
            h1 { margin: 0; font-size: 22px; }
            .summary { display: flex; gap: 10px; font-size: 13px; }
            .pill { padding: 4px 10px; border-radius: 999px; background: color-mix(in srgb, CanvasText 8%, transparent); }
            .story { margin-bottom: 24px; padding: 16px; border-radius: 16px; border: 1px solid color-mix(in srgb, CanvasText 12%, transparent); background: color-mix(in srgb, CanvasText 3%, transparent); }
            .story header { display: flex; justify-content: space-between; align-items: center; margin-bottom: 12px; gap: 12px; }
            .story h2 { margin: 2px 0; font-size: 16px; }
            .cat { font-size: 11px; text-transform: uppercase; letter-spacing: 0.06em; opacity: 0.65; }
            .variant { font-size: 12px; opacity: 0.7; }
            .badge { font-size: 11px; font-weight: 700; padding: 4px 8px; border-radius: 999px; }
            .badge.pass { background: #1e8e3e22; color: #1e8e3e; }
            .badge.recorded { background: #1a73e822; color: #1a73e8; }
            .badge.diff { background: #d9302522; color: #d93025; }
            .panes { display: flex; flex-wrap: wrap; gap: 16px; align-items: flex-start; }
            figure { margin: 0; }
            figcaption { font-size: 11px; opacity: 0.65; margin-bottom: 6px; }
            img { max-width: 380px; height: auto; border-radius: 12px; border: 1px solid color-mix(in srgb, CanvasText 14%, transparent); display: block; }
        </style>
        </head>
        <body>
            <div class="top">
                <h1>REED Design System — Storybook &amp; Chromatic Report</h1>
                <div class="summary">
                    <span class="pill">Total: \(entries.count)</span>
                    <span class="pill">Pass: \(passCount)</span>
                    <span class="pill">Recorded: \(recordedCount)</span>
                    <span class="pill">Diffs: \(diffCount)</span>
                </div>
            </div>
            \(cardsHTML)
        </body>
        </html>
        """
        try html.write(to: htmlURL, atomically: true, encoding: .utf8)
        return htmlURL
    }

    private static func rgbaBytes(from image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    private static func makeImage(from bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        var buffer = bytes
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        return context.makeImage()
    }
}

enum SnapshotError: Error {
    case encodeFailed(String)
}

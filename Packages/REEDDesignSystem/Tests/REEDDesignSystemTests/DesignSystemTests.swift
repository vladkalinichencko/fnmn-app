import AppKit
import CoreGraphics
import Foundation
import ImageIO
import REEDDesignSystem
import SwiftUI
import Testing
import UniformTypeIdentifiers

@MainActor
struct DesignSystemTests {
    private static var snapshotsDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Snapshots", isDirectory: true)
    }

    private static var reportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/REED/design-diffs", isDirectory: true)
    }

    @Test
    func layoutMathAndCatalogAreValid() {
        #expect(REEDRadius.concentric(38, inset: 8) == 30)
        #expect(REEDRadius.concentric(8, inset: 16) == 0)
        #expect(REEDRadius.scaledTile(forWidth: REEDMetrics.cardIdealWidth) == REEDRadius.tile)
        #expect(REEDRadius.scaledTile(forWidth: REEDMetrics.cardIdealWidth / 2) == REEDRadius.tile / 2)
        #expect(REEDRadius.scaledTile(forWidth: 0) == 0)
        #expect(REEDMetrics.readingWidth(in: 390) == 390)
        #expect(REEDMetrics.readingWidth(in: 700) == 560)
        #expect(REEDMetrics.readingWidth(in: 1200) == 720)
        #expect(REEDMetrics.cardWidth(in: 180) == 180)
        #expect(REEDMetrics.captionWidth(in: 180) == REEDMetrics.cardWidth(in: 180))
        #expect(REEDCardColumns<SampleItem, EmptyView>.columns(forWidth: 360, idealWidth: 170, spacing: 14) == 2)
        let width = REEDCardColumns<SampleItem, EmptyView>.itemWidth(forWidth: 360, idealWidth: 170, spacing: 14)
        #expect(abs(width - 173) < 0.01)

        let cardSize = REEDCollectionStack<EmptyView>.cardSize(forWidth: 180)
        let fanBox = REEDCollectionStack<EmptyView>.boundingSize(for: cardSize)
        #expect(fanBox.width > cardSize.width)
        #expect(fanBox.height > cardSize.height)
        let recoveredWidth = REEDCollectionStack<EmptyView>.maxCardWidth(fitting: fanBox.width)
        #expect(abs(recoveredWidth - cardSize.width) < 0.1)

        for aspectRatio in [0.5, 0.74, 1.0, 1.5] {
            for availableWidth in [120.0, 180.0, 260.0, 420.0] {
                let fittedWidth = REEDCollectionStack<EmptyView>.maxCardWidth(
                    fitting: availableWidth,
                    aspectRatio: aspectRatio
                )
                let fittedSize = REEDCollectionStack<EmptyView>.cardSize(
                    forWidth: fittedWidth,
                    aspectRatio: aspectRatio
                )
                let fittedBox = REEDCollectionStack<EmptyView>.boundingSize(for: fittedSize)
                #expect(abs(fittedBox.width - availableWidth) < 0.01)
            }
        }
        #expect(REEDCollectionStack<EmptyView>.maxCardWidth(fitting: 0) == 0)
        #expect(REEDCollectionStack<EmptyView>.maxCardWidth(fitting: -10) == 0)

        let ids = REEDCatalog.stories().map(\.id)
        #expect(ids.count == 6)
        #expect(Set(ids).count == ids.count)
    }

    @Test
    func snapshotsMatchBaselinesAndGenerateReport() throws {
        _ = NSApplication.shared
        let record = ProcessInfo.processInfo.environment["REED_RECORD_SNAPSHOTS"] == "1"
        let imagesDirectory = Self.reportDirectory.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)

        var cards: [String] = []
        var failures: [String] = []

        for story in REEDCatalog.stories() {
            let schemes: [(String, ColorScheme)] = [("light", .light), ("dark", .dark)]
            for (schemeName, scheme) in schemes {
                let key = "\(story.id)__\(schemeName)"
                let content = story.bodyView
                    .frame(width: story.width)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2.0
                guard let rendered = renderer.cgImage else {
                    failures.append("\(key): render failed")
                    continue
                }

                let actualFile = "\(key).png"
                try Self.writePNG(rendered, to: imagesDirectory.appendingPathComponent(actualFile))

                let baselineURL = Self.snapshotsDirectory.appendingPathComponent(actualFile)
                if record || !FileManager.default.fileExists(atPath: baselineURL.path) {
                    try Self.writePNG(rendered, to: baselineURL)
                    cards.append(Self.cardHTML(title: "\(story.title) (\(schemeName))", status: "RECORDED", image: actualFile))
                    continue
                }

                guard let baseline = Self.readPNG(at: baselineURL) else {
                    failures.append("\(key): unreadable baseline")
                    continue
                }
                let mismatch = Self.mismatchRatio(actual: rendered, baseline: baseline)
                if mismatch > 0.0005 {
                    failures.append("\(key): \(String(format: "%.2f", mismatch * 100))% diff")
                    cards.append(Self.cardHTML(title: "\(story.title) (\(schemeName))", status: "DIFF", image: actualFile))
                } else {
                    cards.append(Self.cardHTML(title: "\(story.title) (\(schemeName))", status: "PASS", image: actualFile))
                }
            }
        }

        let html = """
        <!doctype html><meta charset="utf-8"><title>REED Design System</title>
        <style>body{font-family:-apple-system,sans-serif;margin:24px;color-scheme:light dark}
        .grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(320px,1fr));gap:16px}
        .card{border:1px solid #8884;border-radius:14px;padding:12px}
        img{max-width:100%;border-radius:10px;display:block;margin-top:8px}</style>
        <h1>REED Design System (\(cards.count) snapshots)</h1><div class="grid">\(cards.joined())</div>
        """
        let reportURL = Self.reportDirectory.appendingPathComponent("index.html")
        try html.write(to: reportURL, atomically: true, encoding: .utf8)
        #expect(failures.isEmpty, "Visual regressions (open \(reportURL.path)): \(failures.joined(separator: ", "))")
    }

    private static func cardHTML(title: String, status: String, image: String) -> String {
        "<div class='card'><strong>\(title)</strong> · \(status)<img src='images/\(image)'></div>"
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return
        }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    private static func readPNG(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func mismatchRatio(actual: CGImage, baseline: CGImage) -> Double {
        guard actual.width == baseline.width, actual.height == baseline.height else {
            return 1
        }
        let count = actual.width * actual.height
        guard let a = rgba(actual), let b = rgba(baseline), count > 0 else {
            return 1
        }
        var mismatched = 0
        for index in 0 ..< count {
            let offset = index * 4
            if abs(Int(a[offset]) - Int(b[offset])) > 2
                || abs(Int(a[offset + 1]) - Int(b[offset + 1])) > 2
                || abs(Int(a[offset + 2]) - Int(b[offset + 2])) > 2
                || abs(Int(a[offset + 3]) - Int(b[offset + 3])) > 2 {
                mismatched += 1
            }
        }
        return Double(mismatched) / Double(count)
    }

    private static func rgba(_ image: CGImage) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let context = CGContext(
            data: &bytes,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }
}

private struct SampleItem: Identifiable {
    let id: String
}

import CoreGraphics
import Foundation
import REEDDesignSystem
import SwiftUI
import Testing

@MainActor
struct ChromaticSnapshotTests {
    private static var snapshotsDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Snapshots", isDirectory: true)
    }

    @Test
    func differDetectsVisualRegressionAndProducesDiffImage() {
        let red = makeSolidImage(red: 220, green: 30, blue: 30, width: 40, height: 40)
        let blue = makeSolidImage(red: 30, green: 80, blue: 220, width: 40, height: 40)

        let identical = SnapshotEngine.compare(actual: red, baseline: red)
        #expect(identical.passed)
        #expect(identical.mismatchedPixels == 0)
        #expect(identical.diffImage == nil)

        let regression = SnapshotEngine.compare(actual: blue, baseline: red)
        #expect(!regression.passed)
        #expect(regression.mismatchedPixels == 1600)
        #expect(regression.diffImage != nil)
    }

    @Test
    func allStoriesMatchVisualBaselinesAndGenerateChromaticReport() throws {
        let imagesDirectory = SnapshotEngine.reportDirectory.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)

        var entries: [SnapshotReportEntry] = []
        var failures: [String] = []

        for story in REEDStoryCatalog.allStories {
            let variants: [(REEDStoryTheme, DynamicTypeSize, String)] = [
                (.light, .large, "light-standard"),
                (.dark, .large, "dark-standard"),
                (.light, .accessibility1, "light-ax1"),
            ]

            for (theme, typeSize, suffix) in variants {
                let key = "\(story.id)__\(suffix)"
                guard let rendered = SnapshotEngine.render(
                    story: story,
                    theme: theme,
                    dynamicTypeSize: typeSize
                ) else {
                    failures.append("\(key): failed to render image")
                    continue
                }

                let actualFilename = "\(key)__actual.png"
                let actualURL = imagesDirectory.appendingPathComponent(actualFilename)
                try SnapshotEngine.writePNG(rendered, to: actualURL)

                let baselineURL = Self.snapshotsDirectory.appendingPathComponent("\(key).png")
                let baselineExists = FileManager.default.fileExists(atPath: baselineURL.path)

                if SnapshotEngine.shouldRecord || !baselineExists {
                    try SnapshotEngine.writePNG(rendered, to: baselineURL)
                    entries.append(
                        SnapshotReportEntry(
                            key: key,
                            title: story.title,
                            category: story.category.rawValue,
                            variantLabel: "\(story.width.label) · \(suffix)",
                            status: .recorded,
                            mismatchPercent: 0,
                            actualFile: actualFilename,
                            baselineFile: nil,
                            diffFile: nil
                        )
                    )
                    continue
                }

                guard let baselineImage = SnapshotEngine.readPNG(at: baselineURL) else {
                    failures.append("\(key): unreadable baseline PNG")
                    continue
                }

                let comparison = SnapshotEngine.compare(actual: rendered, baseline: baselineImage)
                if comparison.passed {
                    entries.append(
                        SnapshotReportEntry(
                            key: key,
                            title: story.title,
                            category: story.category.rawValue,
                            variantLabel: "\(story.width.label) · \(suffix)",
                            status: .pass,
                            mismatchPercent: 0,
                            actualFile: actualFilename,
                            baselineFile: nil,
                            diffFile: nil
                        )
                    )
                } else {
                    let baselineCopyFilename = "\(key)__baseline.png"
                    let baselineCopyURL = imagesDirectory.appendingPathComponent(baselineCopyFilename)
                    try SnapshotEngine.writePNG(baselineImage, to: baselineCopyURL)

                    var diffFilename: String?
                    if let diffImage = comparison.diffImage {
                        let name = "\(key)__diff.png"
                        try SnapshotEngine.writePNG(
                            diffImage,
                            to: imagesDirectory.appendingPathComponent(name)
                        )
                        diffFilename = name
                    }

                    let percent = comparison.mismatchRatio * 100
                    failures.append("\(key): \(String(format: "%.2f", percent))% pixels differed")
                    entries.append(
                        SnapshotReportEntry(
                            key: key,
                            title: story.title,
                            category: story.category.rawValue,
                            variantLabel: "\(story.width.label) · \(suffix)",
                            status: .diff,
                            mismatchPercent: percent,
                            actualFile: actualFilename,
                            baselineFile: baselineCopyFilename,
                            diffFile: diffFilename
                        )
                    )
                }
            }
        }

        let reportURL = try SnapshotEngine.writeChromaticReport(entries: entries)
        #expect(FileManager.default.fileExists(atPath: reportURL.path))
        #expect(failures.isEmpty, "Visual regressions detected (open \(reportURL.path)): \(failures.joined(separator: "; "))")
    }

    private func makeSolidImage(red: UInt8, green: UInt8, blue: UInt8, width: Int, height: Int) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for index in 0 ..< (width * height) {
            let offset = index * 4
            bytes[offset] = red
            bytes[offset + 1] = green
            bytes[offset + 2] = blue
            bytes[offset + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }
}

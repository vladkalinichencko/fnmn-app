import CoreGraphics
import CoreImage
import Foundation
import SwiftUI

public struct REEDCardVignette: View {
    public var cornerRadius: CGFloat
    public var lineWidth: CGFloat
    public var blurRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    public init(
        cornerRadius: CGFloat = REEDRadius.tile,
        lineWidth: CGFloat = 20,
        blurRadius: CGFloat = 12
    ) {
        self.cornerRadius = cornerRadius
        self.lineWidth = lineWidth
        self.blurRadius = blurRadius
    }

    public var body: some View {
        let scale = max(displayScale, 1)
        let isDark = colorScheme == .dark
        let slice = Self.nineSlice(
            isDark: isDark,
            cornerRadius: cornerRadius,
            lineWidth: lineWidth,
            blurRadius: blurRadius,
            scale: scale
        )
        Group {
            if let slice {
                Image(decorative: slice.image, scale: scale)
                    .resizable(
                        capInsets: EdgeInsets(
                            top: slice.capInset,
                            leading: slice.capInset,
                            bottom: slice.capInset,
                            trailing: slice.capInset
                        ),
                        resizingMode: .stretch
                    )
            }
        }
        .allowsHitTesting(false)
    }

    public struct NineSlice: @unchecked Sendable {
        public let image: CGImage
        public let capInset: CGFloat
        public let contentsCenter: CGRect
    }

    private struct CacheKey: Hashable {
        let isDark: Bool
        let cornerRadius: Int
        let lineWidth: Int
        let blurRadius: Int
        let scale: Int
    }

    private final class CacheStore: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [CacheKey: NineSlice] = [:]

        func value(for key: CacheKey) -> NineSlice? {
            lock.lock()
            defer {
                lock.unlock()
            }
            return entries[key]
        }

        func store(_ slice: NineSlice, for key: CacheKey) {
            lock.lock()
            defer {
                lock.unlock()
            }
            entries[key] = slice
        }
    }

    private static let cacheStore = CacheStore()
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    public static func nineSlice(
        isDark: Bool,
        cornerRadius: CGFloat = REEDRadius.tile,
        lineWidth: CGFloat = 20,
        blurRadius: CGFloat = 12,
        scale: CGFloat = 2
    ) -> NineSlice? {
        let roundedScale = max(Int(scale.rounded()), 1)
        let key = CacheKey(
            isDark: isDark,
            cornerRadius: Int(cornerRadius.rounded()),
            lineWidth: Int(lineWidth.rounded()),
            blurRadius: Int(blurRadius.rounded()),
            scale: roundedScale
        )
        if let existing = cacheStore.value(for: key) {
            return existing
        }

        let scaleFloat = CGFloat(roundedScale)
        let capInset = ceil(max(cornerRadius, lineWidth / 2 + blurRadius * 2.5))
        let stretchSpan: CGFloat = 8
        let logicalSize = capInset * 2 + stretchSpan
        let pixelSize = Int(logicalSize * scaleFloat)
        let padPoints = ceil(blurRadius * 2 + lineWidth)
        let canvasLogicalSize = logicalSize + padPoints * 2
        let canvasPixels = Int(canvasLogicalSize * scaleFloat)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let strokeContext = CGContext(
            data: nil,
            width: canvasPixels,
            height: canvasPixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        strokeContext.scaleBy(x: scaleFloat, y: scaleFloat)
        let rect = CGRect(x: padPoints, y: padPoints, width: logicalSize, height: logicalSize)
        let path = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: rect).cgPath
        let white = isDark ? REEDColor.darkCardWhite : REEDColor.lightCardWhite
        let alpha = isDark ? REEDColor.darkCardVignetteAlpha : REEDColor.lightCardVignetteAlpha
        strokeContext.setStrokeColor(CGColor(gray: white, alpha: alpha))
        strokeContext.setLineWidth(lineWidth)
        strokeContext.addPath(path)
        strokeContext.strokePath()

        guard let unblurred = strokeContext.makeImage(),
              let filter = CIFilter(name: "CIGaussianBlur") else {
            return nil
        }
        let ciInput = CIImage(cgImage: unblurred)
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(blurRadius * scaleFloat, forKey: kCIInputRadiusKey)
        let cropRect = CGRect(
            x: padPoints * scaleFloat,
            y: padPoints * scaleFloat,
            width: CGFloat(pixelSize),
            height: CGFloat(pixelSize)
        )
        guard let blurredCI = filter.outputImage?.cropped(to: cropRect),
              let blurredCG = ciContext.createCGImage(blurredCI, from: cropRect),
              let finalContext = CGContext(
                data: nil,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
              ) else {
            return nil
        }

        finalContext.scaleBy(x: scaleFloat, y: scaleFloat)
        let clipRect = CGRect(x: 0, y: 0, width: logicalSize, height: logicalSize)
        let clipPath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: clipRect).cgPath
        finalContext.addPath(clipPath)
        finalContext.clip()
        finalContext.draw(blurredCG, in: clipRect)

        guard let finalImage = finalContext.makeImage() else {
            return nil
        }
        let normalizedCap = capInset / logicalSize
        let normalizedSpan = stretchSpan / logicalSize
        let slice = NineSlice(
            image: finalImage,
            capInset: capInset,
            contentsCenter: CGRect(x: normalizedCap, y: normalizedCap, width: normalizedSpan, height: normalizedSpan)
        )
        cacheStore.store(slice, for: key)
        return slice
    }
}

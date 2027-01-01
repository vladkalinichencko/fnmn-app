import AVFoundation
import UIKit

enum VideoFrameLoader {
    @concurrent
    static func firstFrame(of url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        guard let (image, _) = try? await generator.image(at: .zero) else {
            return nil
        }
        return UIImage(cgImage: image)
    }
}

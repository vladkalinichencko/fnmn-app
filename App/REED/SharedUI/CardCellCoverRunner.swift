import CoreGraphics
import CorePrimitives
import Foundation

@MainActor
final class CardCellCoverRunner {
    private var epoch = EpochFence()
    private let loaderTask = LatestTask()

    func cancel() {
        epoch.invalidate()
        loaderTask.cancel()
    }

    func load(
        url: URL,
        pixels: CGSize,
        apply: @escaping @MainActor (ImageFiles.CachedAsset) -> Void
    ) {
        let token = epoch.next()
        loaderTask.replace { [weak self] in
            let loaded = await ImageFiles.asset(at: url, covering: pixels)
            guard !Task.isCancelled,
                  let self,
                  self.epoch.accepts(token),
                  let loaded else {
                return
            }
            apply(loaded)
        }
    }
}

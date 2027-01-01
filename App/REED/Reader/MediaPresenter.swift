import Foundation
import Observation
import SwiftUI

@Observable
final class MediaPresenter {
    var media: URL?

    func open(_ media: URL) {
        self.media = media
    }

    func close() {
        media = nil
    }
}

extension EnvironmentValues {
    @Entry var mediaZoom: Namespace.ID?
    @Entry var mediaPresenter: MediaPresenter?
}

import Foundation
import REEDDesignSystem

@MainActor @Observable
final class AppToast {
    static let shared = AppToast()

    private(set) var current: REEDToast?

    func show(
        _ message: String,
        systemImage: String? = nil,
        tone: REEDNoticeTone = .info,
        duration: Duration = .seconds(2.8)
    ) {
        guard current?.message != message || current?.tone != tone else {
            return
        }
        current = REEDToast(
            message: message,
            systemImage: systemImage,
            tone: tone,
            duration: duration
        )
    }

    func dismiss() {
        current = nil
    }
}

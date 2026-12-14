import SwiftUI

public struct REEDToolbarButton: View {
    public let title: String
    public let systemImage: String
    public let action: () -> Void

    public init(
        _ title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .foregroundStyle(.primary)
        }
        .tint(nil)
    }
}

public extension View {
    func reedToolbarChrome() -> some View {
        foregroundStyle(.primary)
            .tint(nil)
    }
}

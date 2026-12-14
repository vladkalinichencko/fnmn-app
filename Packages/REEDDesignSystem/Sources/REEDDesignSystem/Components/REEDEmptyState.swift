import SwiftUI

public struct REEDEmptyState: View {
    public let title: String
    public let systemImage: String
    public var description: String?

    public init(
        _ title: String,
        systemImage: String,
        description: String? = nil
    ) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
    }

    public var body: some View {
        if let description {
            ContentUnavailableView(
                title,
                systemImage: systemImage,
                description: Text(description)
            )
        } else {
            ContentUnavailableView(title, systemImage: systemImage)
        }
    }
}

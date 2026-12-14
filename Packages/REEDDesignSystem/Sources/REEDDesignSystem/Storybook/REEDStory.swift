import SwiftUI

public enum REEDStoryCategory: String, CaseIterable, Sendable {
    case tokens = "Tokens"
    case surfaces = "Surfaces"
    case controls = "Controls"
    case layout = "Layout"
    case navigation = "Navigation"
    case components = "Components"
    case reader = "Reader Chrome"
    case widgets = "Widgets"
}

public enum REEDStoryTheme: String, CaseIterable, Sendable {
    case light
    case dark

    public var colorScheme: ColorScheme {
        switch self {
        case .light:
            .light
        case .dark:
            .dark
        }
    }
}

public enum REEDStoryWidth: Sendable {
    case popover
    case compact
    case regular

    public var points: CGFloat {
        switch self {
        case .popover:
            REEDMetrics.popoverWidth
        case .compact:
            375
        case .regular:
            680
        }
    }

    public var label: String {
        switch self {
        case .popover:
            "popover-320"
        case .compact:
            "compact-375"
        case .regular:
            "regular-680"
        }
    }
}

public struct REEDStory: Identifiable, @unchecked Sendable {
    public let id: String
    public let title: String
    public let category: REEDStoryCategory
    public let width: REEDStoryWidth
    public let makeView: @MainActor () -> AnyView

    public init<Content: View>(
        id: String,
        title: String,
        category: REEDStoryCategory,
        width: REEDStoryWidth = .compact,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.width = width
        self.makeView = {
            AnyView(content())
        }
    }
}

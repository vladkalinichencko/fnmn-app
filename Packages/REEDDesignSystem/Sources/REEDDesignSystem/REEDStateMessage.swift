import SwiftUI

public enum REEDStateMessagePlacement: Sendable {
    case screen
    case embedded
}

public struct REEDStateMessage<Description: View, Actions: View>: View {
    public let title: String
    public var systemImage: String
    public var placement: REEDStateMessagePlacement
    public let description: Description
    public let actions: Actions

    public init(
        _ title: String,
        systemImage: String,
        placement: REEDStateMessagePlacement = .screen,
        @ViewBuilder description: () -> Description,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.systemImage = systemImage
        self.placement = placement
        self.description = description()
        self.actions = actions()
    }

    public var body: some View {
        let content = VStack(
            alignment: .leading,
            spacing: placement == .screen ? REEDSpacing.md : REEDSpacing.sm
        ) {
            Image(systemName: systemImage)
                .font(.system(size: placement == .screen ? 36 : 28, weight: .medium))
                .foregroundStyle(REEDColor.metaText)

            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                Text(title)
                    .font(placement == .screen ? .title3.weight(.semibold) : .headline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)

                if Description.self != EmptyView.self {
                    description
                        .font(placement == .screen ? .callout : .subheadline)
                        .foregroundStyle(REEDColor.metaText)
                        .multilineTextAlignment(.leading)
                }
            }

            if Actions.self != EmptyView.self {
                VStack(alignment: .leading, spacing: REEDSpacing.sm) {
                    actions
                }
                .font(.system(.body, design: .default))
                .padding(.top, placement == .screen ? REEDSpacing.xs : 0)
            }
        }
        .frame(maxWidth: placement == .screen ? 360 : .infinity, alignment: .leading)

        switch placement {
        case .screen:
            content
                .padding(.horizontal, REEDSpacing.gutter * 1.5)
                .padding(.vertical, REEDSpacing.section)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        case .embedded:
            content
                .padding(REEDMetrics.cardPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

extension REEDStateMessage where Description == Text {
    public init(
        _ title: String,
        systemImage: String,
        message: String,
        placement: REEDStateMessagePlacement = .screen,
        @ViewBuilder actions: () -> Actions
    ) {
        self.init(
            title,
            systemImage: systemImage,
            placement: placement,
            description: {
                Text(message)
            },
            actions: actions
        )
    }
}

extension REEDStateMessage where Description == EmptyView {
    public init(
        _ title: String,
        systemImage: String,
        placement: REEDStateMessagePlacement = .screen,
        @ViewBuilder actions: () -> Actions
    ) {
        self.init(
            title,
            systemImage: systemImage,
            placement: placement,
            description: {
                EmptyView()
            },
            actions: actions
        )
    }
}

extension REEDStateMessage where Description == Text, Actions == EmptyView {
    public init(
        _ title: String,
        systemImage: String,
        message: String,
        placement: REEDStateMessagePlacement = .screen
    ) {
        self.init(title, systemImage: systemImage, message: message, placement: placement) {
            EmptyView()
        }
    }
}

extension REEDStateMessage where Description == EmptyView, Actions == EmptyView {
    public init(
        _ title: String,
        systemImage: String,
        placement: REEDStateMessagePlacement = .screen
    ) {
        self.init(title, systemImage: systemImage, placement: placement) {
            EmptyView()
        }
    }
}

public struct REEDWidgetEmptyState: View {
    public let title: String
    public let systemImage: String

    public init(title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.sm) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

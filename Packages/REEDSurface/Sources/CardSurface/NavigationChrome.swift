import REEDDesignSystem
import SwiftUI

public extension View {
    func leadingNavigationTitle(_ title: String) -> some View {
        modifier(
            LeadingNavigationTitle(title: title) {
                EmptyView()
            }
        )
    }
}

public struct LeadingNavigationTitle<Accessory: View>: ViewModifier {
    public let title: String
    @ViewBuilder public let accessory: () -> Accessory

    public init(title: String, @ViewBuilder accessory: @escaping () -> Accessory) {
        self.title = title
        self.accessory = accessory
    }

    public func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            #if targetEnvironment(macCatalyst)
            .toolbarTitleDisplayMode(.inline)
            #else
            .toolbarTitleDisplayMode(.automatic)
            #endif
            .toolbar {
                #if targetEnvironment(macCatalyst)
                ToolbarItem(placement: .title) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.headline.weight(.semibold))
                            .lineLimit(1)
                        accessory()
                    }
                }
                #elseif os(iOS)
                ToolbarItem(placement: .largeTitle) {
                    HStack(spacing: 10) {
                        Text(title)
                            .font(.largeTitle.weight(.bold))
                            .lineLimit(1)
                        accessory()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                #else
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.headline.weight(.semibold))
                            .lineLimit(1)
                        accessory()
                    }
                }
                #endif
            }
    }
}

public struct SettingsToolbarButton: View {
    public let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Label("Settings", systemImage: "gearshape")
                .foregroundStyle(.primary)
        }
        .tint(nil)
    }
}

public struct CloudStatusIcon: View {
    public let label: String
    public var failed: Bool

    public init(label: String, failed: Bool = false) {
        self.label = label
        self.failed = failed
    }

    public var body: some View {
        Image(systemName: failed ? "exclamationmark.icloud" : "icloud.and.arrow.down")
            .font(.title3)
            .foregroundStyle(.orange)
            .accessibilityLabel(label)
    }
}

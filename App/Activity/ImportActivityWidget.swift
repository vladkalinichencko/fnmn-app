#if !targetEnvironment(macCatalyst)
import ActivityKit
#endif
import REEDDesignSystem
import SwiftUI
import WidgetKit

#if !targetEnvironment(macCatalyst)
struct ImportActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ImportActivityAttributes.self) { context in
            HStack(spacing: REEDSpacing.md) {
                Image(systemName: "arrow.down.doc")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: REEDSpacing.xxs) {
                    Text(context.attributes.title)
                        .font(.headline)
                    Text(context.state.status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                REEDProgressRing(fraction: context.state.fraction)
                    .frame(width: REEDMetrics.headerButtonSize, height: REEDMetrics.headerButtonSize)
            }
            .padding(REEDSpacing.gutter)
            .tint(REEDColor.accent)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.state.status)
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        ShareDone(fraction: context.state.fraction)
                    }
                }
            } compactLeading: {
                Image(systemName: "arrow.down.doc")
            } compactTrailing: {
                ShareDone(fraction: context.state.fraction)
            } minimal: {
                ShareDone(fraction: context.state.fraction)
            }
        }
    }
}

private struct ShareDone: View {
    let fraction: Double?

    var body: some View {
        REEDProgressRing(fraction: fraction)
            .frame(width: 18, height: 18)
            .tint(REEDColor.accent)
    }
}
#endif

@main
struct ImportActivityBundle: WidgetBundle {
    var body: some Widget {
        #if !targetEnvironment(macCatalyst)
        ImportActivityWidget()
        #endif
        ContinueWidget()
    }
}

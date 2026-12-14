import REEDDesignSystem
import SwiftUI
import WidgetKit

typealias ProgressLine = REEDProgressLine
typealias WidgetSectionHeader = REEDWidgetSectionHeader

enum WidgetLayout {
    static let spacing: CGFloat = REEDMetrics.widgetSpacing
    static let gap: CGFloat = REEDMetrics.widgetGap
    static let headerHeight: CGFloat = REEDMetrics.widgetHeaderHeight
    static let coverRadius: CGFloat = REEDRadius.cover

    struct ContinuePlan: Equatable {
        var featured: Bool
        var rows: Int
        var columns: Int
        var itemCount: Int
    }

    static func continuePlan(for family: WidgetFamily) -> ContinuePlan {
        switch family {
        case .systemSmall:
            return ContinuePlan(featured: false, rows: 1, columns: 1, itemCount: 1)
        case .systemMedium:
            return ContinuePlan(featured: false, rows: 2, columns: 1, itemCount: 2)
        case .systemLarge:
            return ContinuePlan(featured: true, rows: 2, columns: 1, itemCount: 3)
        case .systemExtraLarge:
            return ContinuePlan(featured: true, rows: 4, columns: 2, itemCount: 7)
        case .systemExtraLargePortrait:
            return ContinuePlan(featured: true, rows: 5, columns: 1, itemCount: 6)
        default:
            return ContinuePlan(featured: false, rows: 1, columns: 1, itemCount: 1)
        }
    }
}

extension View {
    func progressLine(_ progress: Double?, cornerRadius: CGFloat, color: Color = REEDColor.accent) -> some View {
        reedProgressLine(progress, cornerRadius: cornerRadius, color: color)
    }
}

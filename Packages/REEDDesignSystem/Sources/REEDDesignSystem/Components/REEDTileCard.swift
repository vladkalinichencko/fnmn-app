import SwiftUI

public struct REEDTileCard<Content: View>: View {
    public var progress: Double?
    public var progressColor: Color
    private let content: Content

    public init(
        progress: Double? = nil,
        progressColor: Color = REEDColor.accent,
        @ViewBuilder content: () -> Content
    ) {
        self.progress = progress
        self.progressColor = progressColor
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: REEDRadius.tile)
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(REEDMetrics.cardPadding)
            .padding(.bottom, (progress ?? 0) > 0 ? REEDMetrics.progressClearance - REEDMetrics.cardPadding : 0)
            .reedProgressLine(progress, cornerRadius: REEDRadius.tile, color: progressColor)
            .clipShape(shape)
            .reedPlate(in: shape)
            .contentShape(shape)
    }
}

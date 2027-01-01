import REEDCore
import SwiftUI
import REEDDesignSystem
import UIKit

struct ReadingLineView: View {
    let reader: ReaderCoordinator
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ReaderAppearance.lineSideKey) private var side = ReadingLineSide.left

    var body: some View {
        if let activeLine = reader.state.line,
           let contentY = reader.y(of: activeLine) {
            ReadingLineHost(
                reader: reader,
                contentY: contentY,
                side: side,
                isDark: colorScheme == .dark
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: side.opposite)
        }
    }
}

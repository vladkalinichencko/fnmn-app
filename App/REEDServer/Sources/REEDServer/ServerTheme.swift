import SwiftUI

enum ServerTheme {
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
    }

    enum Radius {
        static let sm: CGFloat = 6
        static let md: CGFloat = 10
    }

    enum Metrics {
        static let popoverWidth: CGFloat = 380
        static let jobsMaxHeight: CGFloat = 210
        static let statusDotSize: CGFloat = 8
    }

    static let accent = Color.red
    static let surfaceBackground = Color(nsColor: .controlBackgroundColor)
    static let border = Color(nsColor: .separatorColor)
}

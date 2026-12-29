import REEDCore
import SwiftUI
import Textual
import REEDDesignSystem

enum ReaderBackground: String, CaseIterable, Identifiable {
    case plain, gray, paper

    var id: String {
        rawValue
    }

    var name: String {
        switch self {
        case .plain:
            return "Black & White"
        case .gray:
            return "Gray"
        case .paper:
            return "Paper"
        }
    }

    private var page: (light: UIColor, dark: UIColor) {
        switch self {
        case .plain:
            return (UIColor(white: 1, alpha: 1), UIColor(white: 0, alpha: 1))
        case .gray:
            return (UIColor(white: 0.88, alpha: 1), UIColor(white: 0.17, alpha: 1))
        case .paper:
            return (
                UIColor(red: 0.95, green: 0.915, blue: 0.84, alpha: 1),
                UIColor(red: 0.18, green: 0.15, blue: 0.11, alpha: 1)
            )
        }
    }

    var canvas: Color {
        Self.adaptive(light: page.light, dark: page.dark)
    }

    var plate: Color {
        Self.adaptive(
            light: PageColors.plate(on: page.light, dark: false),
            dark: PageColors.plate(on: page.dark, dark: true)
        )
    }

    var swatch: Image {
        let swatchSize = CGSize(width: 22, height: 22)
        let resolvedPageColor = UIColor(canvas)
        let renderedImage = UIGraphicsImageRenderer(size: swatchSize).image { context in
            let circleRect = CGRect(origin: .zero, size: swatchSize).insetBy(dx: 1, dy: 1)
            resolvedPageColor
                .resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
                .setFill()
            context.cgContext.fillEllipse(in: circleRect)

            resolvedPageColor
                .resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
                .setFill()
            context.cgContext.addArc(
                center: CGPoint(x: 11, y: 11),
                radius: 10,
                startAngle: -.pi / 2,
                endAngle: .pi / 2,
                clockwise: false
            )
            context.cgContext.fillPath()

            UIColor.separator.setStroke()
            context.cgContext.setLineWidth(1)
            context.cgContext.strokeEllipse(in: circleRect)
        }

        return Image(uiImage: renderedImage.withRenderingMode(.alwaysOriginal))
    }

    var link: Color {
        guard self != .plain else {
            return REEDColor.accent
        }
        return Self.adaptive(
            light: PageColors.link(on: page.light, dark: false),
            dark: PageColors.link(on: page.dark, dark: true)
        )
    }

    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

enum PageColors {
    static func plate(on page: UIColor, dark: Bool) -> UIColor {
        if dark {
            return page.mixed(with: .white, by: 0.12)
        }
        return page.luminance > 0.95
            ? page.mixed(with: .black, by: 0.05)
            : page.mixed(with: .white, by: 0.35)
    }

    static func link(on page: UIColor, dark: Bool) -> UIColor {
        let plateColor = plate(on: page, dark: dark)
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        page.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)

        let targetSaturation: CGFloat = saturation > 0.02 ? (dark ? 0.5 : 0.9) : 0
        let brightnessSteps = stride(from: 0.0, through: 1.0, by: 0.01).map {
            CGFloat(dark ? $0 : 1 - $0)
        }

        return brightnessSteps.lazy
            .map { UIColor(hue: hue, saturation: targetSaturation, brightness: $0, alpha: 1) }
            .first { $0.contrast(with: plateColor) >= 4.5 }
            ?? (dark ? .white : .black)
    }
}

private extension UIColor {
    var rgb: (red: CGFloat, green: CGFloat, blue: CGFloat) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return (red, green, blue)
    }

    func mixed(with other: UIColor, by share: CGFloat) -> UIColor {
        let baseComponents = rgb
        let targetComponents = other.rgb
        return UIColor(
            red: baseComponents.red + (targetComponents.red - baseComponents.red) * share,
            green: baseComponents.green + (targetComponents.green - baseComponents.green) * share,
            blue: baseComponents.blue + (targetComponents.blue - baseComponents.blue) * share,
            alpha: 1
        )
    }

    var luminance: CGFloat {
        func linearChannel(_ colorChannel: CGFloat) -> CGFloat {
            colorChannel <= 0.04045 ? colorChannel / 12.92 : pow((colorChannel + 0.055) / 1.055, 2.4)
        }

        let components = rgb
        return 0.2126 * linearChannel(components.red)
            + 0.7152 * linearChannel(components.green)
            + 0.0722 * linearChannel(components.blue)
    }

    func contrast(with other: UIColor) -> CGFloat {
        let baseLuminance = luminance
        let otherLuminance = other.luminance
        return (max(baseLuminance, otherLuminance) + 0.05) / (min(baseLuminance, otherLuminance) + 0.05)
    }
}

enum ReaderFont: String, CaseIterable, Identifiable {
    case system, serif, libron, literata, atkinson

    var id: String {
        rawValue
    }

    var name: String {
        switch self {
        case .system:
            return "San Francisco"
        case .serif:
            return "New York"
        case .libron:
            return "Libron"
        case .literata:
            return "Literata"
        case .atkinson:
            return "Atkinson Hyperlegible"
        }
    }

    private var face: String? {
        switch self {
        case .system, .serif:
            return nil
        case .libron:
            return "Libron-Regular"
        case .literata:
            return "Literata-Regular"
        case .atkinson:
            return "AtkinsonHyperlegibleNext-Regular"
        }
    }

    private var design: Font.Design {
        switch self {
        case .system, .atkinson:
            return .default
        case .serif, .libron, .literata:
            return .serif
        }
    }

    func font(_ style: Font.TextStyle, scale: CGFloat = 1) -> Font {
        guard scale == 1 else {
            return font(size: Self.defaultSize(of: style) * scale, weight: .regular)
        }
        guard let face else {
            return .system(style, design: design)
        }
        return .custom(face, size: Self.defaultSize(of: style), relativeTo: style)
    }

    func font(size: CGFloat, weight: Font.Weight) -> Font {
        guard let face else {
            return .system(size: size, weight: weight, design: design)
        }
        return .custom(face, size: size).weight(weight)
    }

    static func pointSize(of style: Font.TextStyle) -> CGFloat {
        let platformStyle: UIFont.TextStyle = switch style {
        case .extraLargeTitle2: .extraLargeTitle2
        case .extraLargeTitle: .extraLargeTitle
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        @unknown default: .body
        }
        return UIFont.preferredFont(forTextStyle: platformStyle).pointSize
    }

    private static func defaultSize(of style: Font.TextStyle) -> CGFloat {
        let platformStyle: UIFont.TextStyle = switch style {
        case .extraLargeTitle2: .extraLargeTitle2
        case .extraLargeTitle: .extraLargeTitle
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
        return UIFont.preferredFont(
            forTextStyle: platformStyle,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
    }
}

enum ReaderLineSpacing: String, CaseIterable, Identifiable {
    case tight, regular, loose

    var id: String {
        rawValue
    }

    var name: String {
        switch self {
        case .tight:
            return "Tight"
        case .regular:
            return "Regular"
        case .loose:
            return "Loose"
        }
    }

    var share: CGFloat {
        switch self {
        case .tight:
            return 0.12
        case .regular:
            return 0.23
        case .loose:
            return 0.5
        }
    }
}

enum ReaderColumn: String, CaseIterable, Identifiable {
    case narrow, regular, wide

    var id: String {
        rawValue
    }

    var name: String {
        switch self {
        case .narrow:
            return "Narrow"
        case .regular:
            return "Regular"
        case .wide:
            return "Wide"
        }
    }

    func width(in screen: CGFloat) -> CGFloat {
        switch self {
        case .narrow:
            return REEDMetrics.readingWidth(in: screen) * 0.86
        case .regular:
            return REEDMetrics.readingWidth(in: screen)
        case .wide:
            return min(screen, max(screen * 0.8, REEDMetrics.minReadingWidth))
        }
    }
}

enum ReaderAppearance {
    static let typeSizeKey = "readerTypeSize"
    static let backgroundKey = "readerBackground"
    static let fontKey = "readerFont"
    static let lineSpacingKey = "readerLineSpacing"
    static let columnKey = "readerColumn"
    static let lineKey = "readerLine"
    static let lineSideKey = "readerLineSide"
    static let lineAutoScrollKey = "readerLineAutoScroll"
    static let tapAdvanceLineKey = "readerTapAdvanceLine"
    static let wordStartsKey = "readerWordStarts"
    static let speedKey = "readerSpeedWordsPerMinute"
    static let speedWordsKey = "readerSpeedWordsPerFrame"
    static let speedPausesKey = "readerSpeedPauses"

    enum SpeedSetting: String, CaseIterable {
        case wordsPerMinute = "readerSpeedWordsPerMinute"
        case wordsPerFrame = "readerSpeedWordsPerFrame"
        case pauses = "readerSpeedPauses"

        func key(_ kind: REEDCore.Material.Kind) -> String {
            "\(rawValue).\(kind == .book ? "book" : "article")"
        }
    }

    static func makeSpeedProfiles(in defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: "readerSpeedProfiles") else {
            return
        }
        defaults.set(true, forKey: "readerSpeedProfiles")
        for kind in [REEDCore.Material.Kind.article, .book] {
            for setting in SpeedSetting.allCases {
                guard let value = defaults.object(forKey: setting.rawValue) else {
                    continue
                }
                if setting == .pauses {
                    defaults.set(SpeedPauseProfile(legacy: value as? String).json, forKey: setting.key(kind))
                } else {
                    defaults.set(value, forKey: setting.key(kind))
                }
            }
        }
    }

    static let sizes: [DynamicTypeSize] = [.xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge]
    static let sizeScales: [CGFloat] = [0.82, 0.90, 0.95, 1.0, 1.12, 1.24, 1.38]
    static let defaultSize = 3

    static func sizeScale(for index: Int) -> CGFloat {
        sizeScales[min(max(index, 0), sizeScales.count - 1)]
    }
}

private struct ReaderTextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var readerTextScale: CGFloat {
        get {
            self[ReaderTextScaleKey.self]
        }
        set {
            self[ReaderTextScaleKey.self] = newValue
        }
    }
}

struct ReaderAppearanceControls: View {
    var showsColumn = true
    @AppStorage(ReaderAppearance.typeSizeKey) private var size = ReaderAppearance.defaultSize
    @AppStorage(ReaderAppearance.backgroundKey) private var background = ReaderBackground.plain
    @AppStorage(ReaderAppearance.fontKey) private var font = ReaderFont.system
    @AppStorage(ReaderAppearance.lineSpacingKey) private var spacing = ReaderLineSpacing.regular
    @AppStorage(ReaderAppearance.columnKey) private var column = ReaderColumn.regular

    var body: some View {
        ControlGroup {
            Button("Smaller", systemImage: "textformat.size.smaller") {
                size = max(size - 1, 0)
            }
            .disabled(size <= 0)
            Button("Larger", systemImage: "textformat.size.larger") {
                size = min(size + 1, ReaderAppearance.sizes.count - 1)
            }
            .disabled(size >= ReaderAppearance.sizes.count - 1)
        }
        .menuActionDismissBehavior(.disabled)
        Picker("Background", selection: $background) {
            ForEach(ReaderBackground.allCases) { option in
                Label {
                    Text(option.name)
                } icon: {
                    option.swatch
                }
                .tag(option)
            }
        }
        .pickerStyle(.palette)
        .menuActionDismissBehavior(.disabled)
        Picker(selection: $font) {
            ForEach(ReaderFont.allCases) { option in
                Text(option.name).tag(option)
            }
        } label: {
            Label("Font", systemImage: "textformat")
            Text(font.name)
        }
        .pickerStyle(.menu)
        Picker(selection: $spacing) {
            ForEach(ReaderLineSpacing.allCases) { option in
                Text(option.name).tag(option)
            }
        } label: {
            Label("Line Spacing", systemImage: "arrow.up.and.down.text.horizontal")
            Text(spacing.name)
        }
        .pickerStyle(.menu)
        if showsColumn {
            Picker(selection: $column) {
                ForEach(ReaderColumn.allCases) { option in
                    Text(option.name).tag(option)
                }
            } label: {
                Label("Column Width", systemImage: "arrow.left.and.right.text.vertical")
                Text(column.name)
            }
            .pickerStyle(.menu)
        }
    }
}

struct ReaderMenu: View {
    let reader: ReaderCoordinator
    let page: URL?
    var isListening = false
    var onListen: (() -> Void)?
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false
    @AppStorage(ReaderAppearance.lineAutoScrollKey) private var autoScrollsLine = false
    @AppStorage(ReaderAppearance.tapAdvanceLineKey) private var tapAdvancesLine = false
    @AppStorage(ReaderAppearance.wordStartsKey) private var boldsWordStarts = false

    private enum ReadingMode: Hashable {
        case column, fast, listen
    }

    var body: some View {
        let isColumn = reader.state.speedStart == nil
        Menu {
            Picker("Reading Mode", selection: mode) {
                Label("Reader", systemImage: "doc.plaintext")
                    .tag(ReadingMode.column)
                Label("Fast", systemImage: "bolt.fill")
                    .tag(ReadingMode.fast)
                if onListen != nil {
                    Label("Listen", systemImage: "waveform")
                        .tag(ReadingMode.listen)
                }
            }
            .pickerStyle(.palette)

            Section {
                ReaderAppearanceControls()
            }

            Section {
                if isColumn {
                    Toggle("Reading Line", systemImage: "ruler", isOn: $showsLine)
                    if showsLine {
                        Toggle("Scroll Line to Top", systemImage: "arrow.up.to.line", isOn: $autoScrollsLine)
                        Toggle("Tap to Advance", systemImage: "hand.tap", isOn: $tapAdvancesLine)
                    }
                }
                Toggle("Bold Word Starts", systemImage: "bold", isOn: $boldsWordStarts)
            }

            if isColumn {
                Section {
                    Button("Find in Text", systemImage: "magnifyingglass") {
                        reader.send(.find(true))
                    }
                    let collapsibleHeadingIndices = reader.document.collapsibleHeadings
                    if !collapsibleHeadingIndices.isEmpty {
                        if collapsibleHeadingIndices.isSubset(of: reader.state.folded) {
                            Button("Expand All", systemImage: "arrow.up.left.and.arrow.down.right") {
                                reader.send(.foldAll(false))
                            }
                        } else {
                            Button("Collapse All", systemImage: "arrow.down.right.and.arrow.up.left") {
                                reader.send(.foldAll(true))
                            }
                        }
                    }
                    OpenOriginalButton(itemID: reader.materialID, page: page)
                }
            }
        } label: {
            Label("Reading Options", systemImage: "ellipsis")
                .foregroundStyle(.primary)
        }
    }

    private var mode: Binding<ReadingMode> {
        Binding(
            get: {
                if reader.state.speedStart != nil {
                    return .fast
                }
                return isListening ? .listen : .column
            },
            set: { selectedMode in
                Task { @MainActor in
                    switch selectedMode {
                    case .column:
                        if isListening {
                            onListen?()
                        }
                        reader.send(.speedReading(false))
                    case .fast:
                        if isListening {
                            onListen?()
                        }
                        reader.send(.speedReading(true))
                    case .listen:
                        reader.send(.speedReading(false))
                        if !isListening {
                            onListen?()
                        }
                    }
                }
            }
        )
    }
}

struct ReaderAppearanceModifier: ViewModifier {
    @AppStorage(ReaderAppearance.typeSizeKey) private var size = ReaderAppearance.defaultSize
    @AppStorage(ReaderAppearance.backgroundKey) private var background = ReaderBackground.plain
    @AppStorage(ReaderAppearance.fontKey) private var font = ReaderFont.system
    @AppStorage(ReaderAppearance.lineSpacingKey) private var spacing = ReaderLineSpacing.regular

    func body(content: Content) -> some View {
        let scale = ReaderAppearance.sizeScale(for: size)
        content
            .font(font.font(.body))
            .textual.fontScale(scale)
            .textual.paragraphStyle(ReaderParagraph(lineSpacing: spacing.share))
            .background(background.canvas)
            .environment(\.readerTextScale, scale)
            .environment(\.plateTint, background.plate)
            .textual.inlineStyle(.default.link(.foregroundColor(background.link), .underlineStyle(.single)))
    }
}

private struct ReaderParagraph: StructuredText.ParagraphStyle {
    let lineSpacing: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textual.lineSpacing(.fontScaled(lineSpacing))
            .textual.blockSpacing(.fontScaled(top: 0.8))
    }
}

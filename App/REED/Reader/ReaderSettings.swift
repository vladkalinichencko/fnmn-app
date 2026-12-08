import REEDCore
import SwiftUI
import Textual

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
            return Tokens.accent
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

    func font(_ style: Font.TextStyle) -> Font {
        guard let face else {
            return .system(style, design: design)
        }
        return .custom(face, size: Self.defaultSize(of: style), relativeTo: style)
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
            return Tokens.readingWidth(in: screen) * 0.86
        case .regular:
            return Tokens.readingWidth(in: screen)
        case .wide:
            return min(screen, max(screen * 0.8, Tokens.minReading))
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
    static let defaultSize = 3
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
            Button("Smaller", systemImage: "textformat.size.smaller") { size -= 1 }
                .disabled(size <= 0)
            Button("Larger", systemImage: "textformat.size.larger") { size += 1 }
                .disabled(size >= ReaderAppearance.sizes.count - 1)
        }
        Picker("Background", selection: $background) {
            ForEach(ReaderBackground.allCases) { option in
                Label { Text(option.name) } icon: { option.swatch }
                    .tag(option)
            }
        }
        .pickerStyle(.palette)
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
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Label("Reading Options", systemImage: "ellipsis")
                .foregroundStyle(.primary)
        }
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            ReaderOptionsPopover(reader: reader, page: page) {
                isPresented = false
            }
            .presentationCompactAdaptation(.popover)
        }
    }
}

private struct ReaderOptionsPopover: View {
    let reader: ReaderCoordinator
    let page: URL?
    let dismiss: () -> Void
    @AppStorage(ReaderAppearance.typeSizeKey) private var size = ReaderAppearance.defaultSize
    @AppStorage(ReaderAppearance.backgroundKey) private var background = ReaderBackground.plain
    @AppStorage(ReaderAppearance.fontKey) private var font = ReaderFont.system
    @AppStorage(ReaderAppearance.lineSpacingKey) private var spacing = ReaderLineSpacing.regular
    @AppStorage(ReaderAppearance.columnKey) private var column = ReaderColumn.regular
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false
    @AppStorage(ReaderAppearance.wordStartsKey) private var boldsWordStarts = false

    private enum ReadingMode: Hashable {
        case column, fast
    }

    var body: some View {
        let isColumn = reader.state.speedStart == nil
        VStack(alignment: .leading, spacing: 14) {
            Picker("Reading Mode", selection: mode) {
                Label("Reader", systemImage: "doc.plaintext").tag(ReadingMode.column)
                Label("Fast", systemImage: "bolt.fill").tag(ReadingMode.fast)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 10) {
                Button {
                    size = max(size - 1, 0)
                } label: {
                    Image(systemName: "textformat.size.smaller")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .disabled(size <= 0)
                .accessibilityLabel("Smaller")

                Button {
                    size = min(size + 1, ReaderAppearance.sizes.count - 1)
                } label: {
                    Image(systemName: "textformat.size.larger")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .disabled(size >= ReaderAppearance.sizes.count - 1)
                .accessibilityLabel("Larger")
            }

            HStack(spacing: 12) {
                ForEach(ReaderBackground.allCases) { option in
                    Button {
                        background = option
                    } label: {
                        HStack(spacing: 6) {
                            option.swatch
                            Text(option.name)
                                .font(.caption)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(background == option ? Tokens.accent : Color.secondary.opacity(0.25), lineWidth: background == option ? 2 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            VStack(spacing: 10) {
                HStack {
                    Label("Font", systemImage: "textformat")
                    Spacer()
                    Picker("Font", selection: $font) {
                        ForEach(ReaderFont.allCases) { option in
                            Text(option.name).tag(option)
                        }
                    }
                    .labelsHidden()
                }
                HStack {
                    Label("Line Spacing", systemImage: "arrow.up.and.down.text.horizontal")
                    Spacer()
                    Picker("Line Spacing", selection: $spacing) {
                        ForEach(ReaderLineSpacing.allCases) { option in
                            Text(option.name).tag(option)
                        }
                    }
                    .labelsHidden()
                }
                HStack {
                    Label("Column Width", systemImage: "arrow.left.and.right.text.vertical")
                    Spacer()
                    Picker("Column Width", selection: $column) {
                        ForEach(ReaderColumn.allCases) { option in
                            Text(option.name).tag(option)
                        }
                    }
                    .labelsHidden()
                }
            }
            .font(.subheadline)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                if isColumn {
                    Toggle(isOn: $showsLine) {
                        Label("Reading Line", systemImage: "ruler")
                    }
                }
                Toggle(isOn: $boldsWordStarts) {
                    Label("Bold Word Starts", systemImage: "bold")
                }
            }
            .font(.subheadline)

            if isColumn {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        dismiss()
                        reader.send(.find(true))
                    } label: {
                        Label("Find in Text", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)

                    let lowestHeadingIndices = reader.document.lowestHeadings
                    if !lowestHeadingIndices.isEmpty {
                        if lowestHeadingIndices.isSubset(of: reader.state.folded) {
                            Button {
                                dismiss()
                                reader.send(.foldAll(false))
                            } label: {
                                Label("Expand All", systemImage: "arrow.up.left.and.arrow.down.right")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                dismiss()
                                reader.send(.foldAll(true))
                            } label: {
                                Label("Collapse All", systemImage: "arrow.down.right.and.arrow.up.left")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    OpenOriginalButton(itemID: reader.materialID, page: page)
                        .buttonStyle(.plain)
                }
                .font(.subheadline)
            }
        }
        .padding(16)
        .frame(width: 296)
        .tint(Tokens.accent)
    }

    private var mode: Binding<ReadingMode> {
        Binding(
            get: {
                reader.state.speedStart == nil ? .column : .fast
            },
            set: { selectedMode in
                dismiss()
                Task { @MainActor in
                    reader.send(.speedReading(selectedMode == .fast))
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
        content
            .dynamicTypeSize(ReaderAppearance.sizes[min(max(size, 0), ReaderAppearance.sizes.count - 1)])
            .font(font.font(.body))
            .textual.paragraphStyle(ReaderParagraph(lineSpacing: spacing.share))
            .background(background.canvas)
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

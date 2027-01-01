import REEDCore
import REEDDesignSystem
import SwiftUI
import Textual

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
    @AppStorage(ReaderAppearance.typeSizeKey) private var size = ReaderAppearance.defaultSize
    @AppStorage(ReaderAppearance.backgroundKey) private var background = ReaderBackground.plain
    @AppStorage(ReaderAppearance.fontKey) private var font = ReaderFont.system
    @AppStorage(ReaderAppearance.widthKey) private var width = ReaderWidth.comfortable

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
        Picker(selection: $width) {
            ForEach(ReaderWidth.allCases) { option in
                Text(option.name).tag(option)
            }
        } label: {
            Label("Width", systemImage: "arrow.left.and.right")
            Text(width.name)
        }
        .pickerStyle(.menu)
    }
}

struct ReaderAppearanceModifier: ViewModifier {
    @AppStorage(ReaderAppearance.typeSizeKey) private var size = ReaderAppearance.defaultSize
    @AppStorage(ReaderAppearance.backgroundKey) private var background = ReaderBackground.plain
    @AppStorage(ReaderAppearance.fontKey) private var font = ReaderFont.system

    func body(content: Content) -> some View {
        let scale = ReaderAppearance.sizeScale(for: size)
        content
            .textual.fontScale(scale)
            .font(font.font(.body))
            .textual.paragraphStyle(ReaderParagraph(lineSpacing: ReaderAppearance.optimalLineSpacing))
            .reedCanvasBackground(background.canvas)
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

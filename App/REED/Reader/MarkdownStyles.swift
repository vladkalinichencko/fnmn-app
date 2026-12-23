import SwiftUI
import Textual
import REEDDesignSystem

extension View {
    func plateMarkdownStyles() -> some View {
        textual.tableStyle(HairlineTable())
            .textual.blockQuoteStyle(BarQuote())
            .textual.codeBlockStyle(PlateCode())
    }

    func plateText() -> some View {
        textual.overflowMode(.wrap)
            .plateMarkdownStyles()
            .textual.textSelection(.enabled)
    }
}

private struct HairlineTable: StructuredText.TableStyle {
    @Environment(\.pixelLength) private var hairlineWidth

    func makeBody(configuration: Configuration) -> some View {
        Overflow { _ in
            configuration.label
                .fixedSize(horizontal: true, vertical: true)
                .textual.tableCellSpacing(horizontal: hairlineWidth, vertical: hairlineWidth)
                .textual.tableOverlay { layout in
                    Canvas { context, _ in
                        for divider in layout.dividers() {
                            context.fill(Path(divider), with: .color(Color(uiColor: .separator)))
                        }
                    }
                }
                .padding(hairlineWidth)
        }
        .textual.overflowMode(.scroll)
        .textual.blockSpacing(.fontScaled(top: 1.2, bottom: 1.2))
    }
}

private struct BarQuote: StructuredText.BlockQuoteStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .textual.lineSpacing(.fontScaled(0.471))
            .padding(.leading, 14)
            .overlay(alignment: .leading) {
                Capsule().fill(.tertiary).frame(width: 3)
            }
    }
}

private struct PlateCode: StructuredText.CodeBlockStyle {
    func makeBody(configuration: Configuration) -> some View {
        let codeBlockShape = RoundedRectangle(cornerRadius: REEDRadius.code, style: .continuous)

        Overflow {
            configuration.label
                .textual.lineSpacing(.fontScaled(0.39))
                .textual.fontScale(0.882)
                .fixedSize(horizontal: false, vertical: true)
                .monospaced()
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
        }
        .background(Color.primary.opacity(0.05), in: codeBlockShape)
        .clipShape(codeBlockShape)
        .textual.blockSpacing(.fontScaled(top: 0.88, bottom: 0))
    }
}

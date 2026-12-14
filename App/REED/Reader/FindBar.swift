import REEDCore
import REEDDesignSystem
import SwiftUI

struct FindBar: View {
    let reader: ReaderCoordinator
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        let findState = reader.state.find ?? FindState()

        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField(
                "Find in Text",
                text: Binding(
                    get: { findState.query },
                    set: { reader.send(.findQuery($0)) }
                )
            )
            .textFieldStyle(.plain)
            .focused($isFieldFocused)
            .submitLabel(.search)
            .onSubmit {
                reader.send(.findStep(1))
            }

            Text(matchCountLabel(for: findState))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .contentTransition(.numericText())

            REEDIconButton(
                "Previous Match",
                systemImage: "chevron.up",
                size: .control,
                variant: .plain,
                isDisabled: findState.current == nil
            ) {
                reader.send(.findStep(-1))
            }

            REEDIconButton(
                "Next Match",
                systemImage: "chevron.down",
                size: .control,
                variant: .plain,
                isDisabled: findState.current == nil
            ) {
                reader.send(.findStep(1))
            }

            REEDIconButton("Done", systemImage: "xmark", size: .control, variant: .plain) {
                reader.send(.find(false))
            }
        }
        .reedSurface(.floatingCapsule)
        .onAppear {
            isFieldFocused = true
        }
    }

    private func matchCountLabel(for findState: FindState) -> String {
        switch findState.result {
        case .idle:
            return ""
        case .searching:
            return "Searching…"
        case let .matches(matches, currentIndex):
            return matches.isEmpty ? "No Matches" : "\(currentIndex + 1) of \(matches.count)"
        }
    }
}

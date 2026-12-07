import REEDCore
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

            Button("Previous Match", systemImage: "chevron.up") {
                reader.send(.findStep(-1))
            }
            .frame(width: 32, height: 44)
            .disabled(findState.current == nil)

            Button("Next Match", systemImage: "chevron.down") {
                reader.send(.findStep(1))
            }
            .frame(width: 32, height: 44)
            .disabled(findState.current == nil)

            Button("Done", systemImage: "xmark") {
                reader.send(.find(false))
            }
            .frame(width: 32, height: 44)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .padding(.horizontal, 14)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, Tokens.gutter)
        .padding(.vertical, 6)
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

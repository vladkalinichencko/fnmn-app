import REEDCore
import REEDDesignSystem
import SwiftUI

struct ReaderMenu: View {
    let reader: ReaderCoordinator
    let page: URL?
    var isListening = false
    var onListen: (() -> Void)?
    var speedPlayer: SpeedPlayer?
    @AppStorage(ReaderAppearance.lineKey) private var showsLine = false
    @AppStorage(ReaderAppearance.tapAdvanceLineKey) private var tapAdvancesLine = false
    @AppStorage(ReaderAppearance.wordStartsKey) private var boldsWordStarts = false
    @State private var pendingMode: ReadingMode?

    private enum ReadingMode: Hashable {
        case column, fast, listen
    }

    var body: some View {
        let isFast = reader.state.speedStart != nil
        let isColumn = !isFast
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

            if isFast, let speedPlayer {
                SpeedReaderMenuControls(player: speedPlayer)
            }

            Section {
                ReaderAppearanceControls()
            }

            Section {
                if isColumn {
                    Toggle("Reading Line", systemImage: "ruler", isOn: $showsLine)
                    if showsLine {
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
        .task(id: pendingMode) {
            guard let selectedMode = pendingMode else {
                return
            }
            pendingMode = nil
            applyMode(selectedMode)
        }
    }

    private func applyMode(_ selectedMode: ReadingMode) {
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

    private var mode: Binding<ReadingMode> {
        Binding(
            get: {
                if reader.state.speedStart != nil {
                    return .fast
                }
                return isListening ? .listen : .column
            },
            set: { selectedMode in
                pendingMode = selectedMode
            }
        )
    }
}

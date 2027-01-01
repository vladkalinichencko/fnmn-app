import CardSurface
import REEDCore
import REEDDesignSystem
import SwiftUI

struct SettingsScreen: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ServerLink.self) private var server
    @Environment(LibraryDialogs.self) private var dialogs

    @State private var checker = ServerConnectionChecker()

    @AppStorage(ReaderAppearance.lineSideKey) private var readingLineSide = ReadingLineSide.left
    @AppStorage(ItemLayout.storageKey) private var layout = ItemLayout.grid
    @AppStorage(AIHandoff.providerKey) private var aiProvider = AIProvider.chatgpt
    @State private var templates = Dictionary(uniqueKeysWithValues: AIProvider.allCases.map { ($0, PreferenceStore.template(for: $0)) })

    private var prompt: Binding<String> {
        let provider = aiProvider
        return Binding(
            get: { templates[provider] ?? AIHandoff.defaultPrompt },
            set: { text in
                templates[provider] = text
                PreferenceStore.set(text, forKey: provider.promptKey)
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                librarySections
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        checker.cancel()
                        dialogs.send(.dismiss)
                    } label: {
                        Label("Close", systemImage: "xmark")
                            .foregroundStyle(.primary)
                    }
                    .tint(nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark", action: saveAndCheck)
                        .disabled(checker.status == .checking)
                }
            }
        }
        .onAppear {
            if let saved = server.savedConnection() {
                checker.address = saved.endpoint.absoluteString
                checker.token = saved.token
            }
        }
        .onDisappear {
            checker.cancel()
        }
    }

    @ViewBuilder
    private var librarySections: some View {
        @Bindable var checker = checker
        Section {
            Picker("Reading Line Handle", selection: $readingLineSide) {
                ForEach(ReadingLineSide.allCases) { side in
                    Text(side.name).tag(side)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Reading Line")
        } footer: {
            Text("Choose the edge for the reading line handle.")
        }

        Section {
            LayoutPicker(selection: $layout, presentation: .segmented)
        } header: {
            Text("Layout")
        } footer: {
            Text("Choose whether items and collections appear in a grid or a list.")
        }

        Section {
            Picker("Provider", selection: $aiProvider) {
                ForEach(AIProvider.allCases) { provider in
                    Text(provider.displayName).tag(provider)
                }
            }

            TextField("Prompt Template", text: prompt, axis: .vertical)
                .lineLimit(2 ... 5)
                .padding(.vertical, REEDSpacing.xs)

            if prompt.wrappedValue != AIHandoff.defaultPrompt {
                Button("Reset to Default Prompt") {
                    prompt.wrappedValue = AIHandoff.defaultPrompt
                }
                .foregroundStyle(.primary)
            }
        } header: {
            Text("AI Assistant")
        } footer: {
            Text("Selected passages are formatted with this prompt, copied to your clipboard, and opened in \(aiProvider.displayName).")
        }

        Section {
            LabeledContent("Folder", value: library.cloudFolder?.lastPathComponent ?? "Not chosen")
            if library.requiresUserFolderSelection {
                ChooseLibraryFolderButton(title: "Choose Another Folder")
            }
        } header: {
            Text("Library")
        } footer: {
            Text("Every article, video and book lives in this folder in iCloud Drive, and so do the reading places and highlights shared between your devices.")
        }

        Section {
            TextField("https://", text: $checker.address)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Token", text: $checker.token)
        } header: {
            Text("Companion")
        } footer: {
            connectionStatusView
        }
        .disabled(checker.status == .checking)
    }

    @ViewBuilder
    private var connectionStatusView: some View {
        switch checker.status {
        case .editing:
            EmptyView()
        case .checking:
            ProgressView().progressViewStyle(REEDGraySpinner())
        case .connected:
            Label("Connected", systemImage: "checkmark.circle")
        case let .failed(errorMessage):
            Text(errorMessage)
        }
    }

    private func saveAndCheck() {
        checker.saveAndCheck(server: server) {
            dialogs.send(.dismiss)
        }
    }
}

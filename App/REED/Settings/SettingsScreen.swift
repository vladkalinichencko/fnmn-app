import REEDCore
import SwiftUI

enum ConnectionCheck: Equatable {
    case editing
    case checking
    case connected
    case failed(String)

    enum Event {
        case edited
        case saveFailed(String)
        case checkPassed
        case checkFailed(String)
    }

    func send(_ event: Event) -> ConnectionCheck {
        switch event {
        case .edited:
            return .editing
        case let .saveFailed(message):
            return .failed(message)
        case .checkPassed:
            return .connected
        case let .checkFailed(message):
            return .failed(message)
        }
    }
}

struct SettingsScreen: View {
    let pane: SettingsPane

    @Environment(LibraryModel.self) private var library
    @Environment(ServerLink.self) private var server
    @Environment(LibraryDialogs.self) private var dialogs

    @State private var serverAddress = ""
    @State private var serverToken = ""
    @State private var connectionCheck = ConnectionCheck.editing
    @State private var digestSettings = DigestSettings()
    @State private var lastSavedDigestSettings: DigestSettings?
    @State private var digestSettingsSaveTask: Task<Void, Never>?
    @AppStorage(ReaderAppearance.lineSideKey) private var readingLineSide = ReadingLineSide.left

    var body: some View {
        NavigationStack {
            Form {
                switch pane {
                case .library:
                    librarySections
                case .digest:
                    DigestSettingsSections(settings: $digestSettings)
                }
            }
            .navigationTitle(pane == .library ? "Settings" : "Digest")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dialogs.send(.dismiss)
                    } label: {
                        Label("Close", systemImage: "xmark")
                            .foregroundStyle(.primary)
                    }
                }
                if pane == .library {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", systemImage: "checkmark", action: saveAndCheck)
                            .disabled(connectionCheck == .checking)
                    }
                }
            }
        }
        .onAppear {
            loadConnectionState()
        }
        .task(id: pane == .digest ? library.cloudFolder : nil) {
            guard pane == .digest, let cloudFolderURL = library.cloudFolder else {
                return
            }
            let loadedSettings = await Self.loadDigestSettings(from: cloudFolderURL)
            guard !Task.isCancelled else {
                return
            }
            lastSavedDigestSettings = loadedSettings
            digestSettings = loadedSettings
        }
        .onChange(of: digestSettings) { _, updatedSettings in
            guard pane == .digest,
                  let lastSavedDigestSettings,
                  updatedSettings != lastSavedDigestSettings,
                  let cloudFolderURL = library.cloudFolder else {
                return
            }
            self.lastSavedDigestSettings = updatedSettings
            let previousSaveTask = digestSettingsSaveTask
            digestSettingsSaveTask = Task {
                _ = await previousSaveTask?.value
                await Self.saveDigestSettings(updatedSettings, to: cloudFolderURL)
            }
        }
        .onChange(of: serverAddress) {
            connectionCheck = connectionCheck.send(.edited)
        }
        .onChange(of: serverToken) {
            connectionCheck = connectionCheck.send(.edited)
        }
    }

    @ViewBuilder
    private var librarySections: some View {
        Section {
            Picker("Reading Line Handle", selection: $readingLineSide) {
                ForEach(ReadingLineSide.allCases) { side in
                    Text(side.name).tag(side)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Reading Line Handle")
        } footer: {
            Text("The edge of the screen where you drag the red reading line from.")
        }

        Section {
            LabeledContent("Folder", value: library.cloudFolder?.lastPathComponent ?? "Not chosen")
            ChooseLibraryFolderButton(title: "Choose Another Folder")
        } header: {
            Text("Library")
        } footer: {
            Text("Every article, video and book lives in this folder in iCloud Drive, and so do the reading places and highlights shared between your devices.")
        }

        Section {
            TextField("https://", text: $serverAddress)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Token", text: $serverToken)
        } header: {
            Text("Server")
        } footer: {
            connectionStatusView
        }
        .disabled(connectionCheck == .checking)
    }

    @ViewBuilder
    private var connectionStatusView: some View {
        switch connectionCheck {
        case .editing:
            EmptyView()
        case .checking:
            ProgressView().progressViewStyle(GraySpinner())
        case .connected:
            Label("Connected", systemImage: "checkmark.circle")
        case let .failed(errorMessage):
            Text(errorMessage)
        }
    }

    private func loadConnectionState() {
        guard pane == .library else {
            return
        }
        let savedConnection = server.savedConnection()
        serverAddress = savedConnection?.endpoint.absoluteString ?? ""
        serverToken = savedConnection?.token ?? ""
    }

    @concurrent
    private static func loadDigestSettings(from folder: URL) async -> DigestSettings {
        DigestSettings.load(from: folder)
    }

    @concurrent
    private static func saveDigestSettings(_ settings: DigestSettings, to folder: URL) async {
        try? settings.save(to: folder)
    }

    private func saveAndCheck() {
        let candidateConnection: ServerConnection
        do {
            candidateConnection = try ServerConnection(address: serverAddress, token: serverToken)
        } catch {
            connectionCheck = connectionCheck.send(.saveFailed(error.localizedDescription))
            return
        }

        connectionCheck = .checking
        Task {
            do {
                try await server.port.check(connection: candidateConnection)
                try server.save(candidateConnection)
                connectionCheck = connectionCheck.send(.checkPassed)
                dialogs.send(.dismiss)
            } catch {
                connectionCheck = connectionCheck.send(.checkFailed(error.localizedDescription))
            }
        }
    }
}

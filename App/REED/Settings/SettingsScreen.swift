import Foundation
import Observation
import REEDCore
import Security
import SwiftUI
import REEDDesignSystem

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

@MainActor @Observable
final class ServerConnectionChecker {
    var address = "" {
        didSet {
            cancel()
        }
    }
    var token = "" {
        didSet {
            cancel()
        }
    }
    private(set) var status = ConnectionCheck.editing
    @ObservationIgnored private var activeRequestID = 0
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    func cancel() {
        checkTask?.cancel()
        checkTask = nil
        activeRequestID += 1
        status = status.send(.edited)
    }

    @discardableResult
    func saveAndCheck(
        server: ServerLink,
        onSuccess: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        cancel()
        let candidateConnection: ServerConnection
        do {
            candidateConnection = try ServerConnection(address: address, token: token)
        } catch {
            status = status.send(.saveFailed(error.localizedDescription))
            return nil
        }

        let requestID = activeRequestID
        status = .checking

        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else {
                return
            }
            do {
                try await server.port.check(connection: candidateConnection)
                guard !Task.isCancelled, self.activeRequestID == requestID else {
                    return
                }
                try server.save(candidateConnection)
                guard !Task.isCancelled, self.activeRequestID == requestID else {
                    return
                }
                self.checkTask = nil
                self.status = self.status.send(.checkPassed)
                onSuccess()
            } catch {
                guard !Task.isCancelled, self.activeRequestID == requestID else {
                    return
                }
                self.checkTask = nil
                self.status = self.status.send(error is CancellationError ? .edited : .checkFailed(error.localizedDescription))
            }
        }
        checkTask = task
        return task
    }
}

protocol APIKeyStoragePort: Sendable {
    func load(for provider: AIProvider) -> String?
    func save(_ key: String, for provider: AIProvider) throws
    func delete(for provider: AIProvider) throws
}

enum APIKeyStoreError: LocalizedError, Equatable {
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .keychain:
            return "Couldn't update the API key in Keychain."
        }
    }
}

struct KeychainAPIKeyStore: APIKeyStoragePort {
    func load(for provider: AIProvider) -> String? {
        KeychainCredential.apiKey(provider).read()
    }

    func save(_ key: String, for provider: AIProvider) throws {
        do {
            try KeychainCredential.apiKey(provider).save(key)
        } catch let KeychainCredentialError.status(status) {
            throw APIKeyStoreError.keychain(status)
        }
    }

    func delete(for provider: AIProvider) throws {
        do {
            try KeychainCredential.apiKey(provider).delete()
        } catch let KeychainCredentialError.status(status) {
            throw APIKeyStoreError.keychain(status)
        }
    }
}

@MainActor @Observable
final class APIKeyStore {
    private(set) var savedProviders: Set<AIProvider> = []
    private let storage: any APIKeyStoragePort

    init(storage: any APIKeyStoragePort = KeychainAPIKeyStore()) {
        self.storage = storage
    }

    func refresh() {
        var present: Set<AIProvider> = []
        for provider in AIProvider.allCases {
            if let existing = storage.load(for: provider), !existing.isEmpty {
                present.insert(provider)
            }
        }
        savedProviders = present
    }

    func key(for provider: AIProvider) -> String? {
        storage.load(for: provider)
    }

    func save(_ key: String, for provider: AIProvider) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try clear(for: provider)
            return
        }
        try storage.save(trimmed, for: provider)
        savedProviders.insert(provider)
    }

    func clear(for provider: AIProvider) throws {
        try storage.delete(for: provider)
        savedProviders.remove(provider)
    }
}

struct SettingsScreen: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ServerLink.self) private var server
    @Environment(LibraryDialogs.self) private var dialogs

    @State private var checker = ServerConnectionChecker()

    @AppStorage(ReaderAppearance.lineSideKey) private var readingLineSide = ReadingLineSide.left
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
    @AppStorage(AIHandoff.providerKey) private var aiProvider = AIProvider.chatgpt
    @State private var templates = Dictionary(uniqueKeysWithValues: AIProvider.allCases.map { ($0, $0.template()) })

    private var prompt: Binding<String> {
        let provider = aiProvider
        return Binding(
            get: { templates[provider] ?? AIHandoff.defaultPrompt },
            set: { text in
                templates[provider] = text
                UserDefaults.standard.set(text, forKey: provider.promptKey)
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

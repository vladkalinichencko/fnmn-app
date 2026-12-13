import Foundation
import Observation
import REEDCore
import Security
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

@MainActor @Observable
final class ServerConnectionChecker {
    private(set) var status = ConnectionCheck.editing
    private(set) var activeRequestID = 0
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    func fieldEdited() {
        checkTask?.cancel()
        checkTask = nil
        activeRequestID += 1
        status = status.send(.edited)
    }

    func cancel() {
        checkTask?.cancel()
        checkTask = nil
        activeRequestID += 1
        if status == .checking {
            status = .editing
        }
    }

    @discardableResult
    func saveAndCheck(
        address: String,
        token: String,
        server: ServerLink,
        onSuccess: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        let candidateConnection: ServerConnection
        do {
            candidateConnection = try ServerConnection(address: address, token: token)
        } catch {
            checkTask?.cancel()
            checkTask = nil
            activeRequestID += 1
            status = status.send(.saveFailed(error.localizedDescription))
            return nil
        }

        checkTask?.cancel()
        activeRequestID += 1
        let requestID = activeRequestID
        status = .checking

        let task = Task { @MainActor [weak self] in
            guard let self else {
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
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.activeRequestID == requestID else {
                    return
                }
                self.checkTask = nil
                self.status = self.status.send(.checkFailed(error.localizedDescription))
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
    static let service = "local.reed.ai-keys"

    func load(for provider: AIProvider) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let keyData = result as? Data else {
            return nil
        }
        return String(data: keyData, encoding: .utf8)
    }

    func save(_ key: String, for provider: AIProvider) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        let keyData = Data(key.utf8)
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: keyData] as CFDictionary
        )

        if updateStatus == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = keyData
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(newItem as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw APIKeyStoreError.keychain(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw APIKeyStoreError.keychain(updateStatus)
        }
    }

    func delete(for provider: AIProvider) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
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

    @State private var serverAddress = ""
    @State private var serverToken = ""
    @State private var hasLoadedConnection = false
    @State private var checker = ServerConnectionChecker()
    @State private var apiKeyStore = APIKeyStore()
    @State private var apiKeyDrafts: [AIProvider: String] = [:]
    @State private var apiKeyStatusMessage: String?

    @AppStorage(ReaderAppearance.lineSideKey) private var readingLineSide = ReadingLineSide.left
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
    @AppStorage(AIHandoff.providerKey) private var aiProvider = AIProvider.chatgpt
    @AppStorage(AIHandoff.promptKey) private var aiPromptTemplate = AIHandoff.defaultPrompt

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
            loadConnectionState()
            apiKeyStore.refresh()
        }
        .onDisappear {
            checker.cancel()
        }
        .onChange(of: serverAddress) {
            if hasLoadedConnection {
                checker.fieldEdited()
            }
        }
        .onChange(of: serverToken) {
            if hasLoadedConnection {
                checker.fieldEdited()
            }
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
            LayoutPicker(selection: $layout)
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

            TextField("Prompt Template", text: $aiPromptTemplate, axis: .vertical)
                .lineLimit(2 ... 5)

            Button("Reset Prompt") {
                aiPromptTemplate = AIHandoff.defaultPrompt
            }
            .disabled(aiPromptTemplate == AIHandoff.defaultPrompt)
        } header: {
            Text("AI Assistant")
        } footer: {
            Text("Selected passages are formatted with this prompt, copied to your clipboard, and opened in \(aiProvider.displayName).")
        }

        Section {
            ForEach(AIProvider.allCases) { provider in
                apiKeyRow(for: provider)
            }
        } header: {
            Text("Model API Keys")
        } footer: {
            if let apiKeyStatusMessage {
                Text(apiKeyStatusMessage)
            } else {
                Text("Optional API keys for editing and rewriting actions. Keys are stored only in Keychain on this device.")
            }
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
        .disabled(checker.status == .checking)
    }

    private func apiKeyRow(for provider: AIProvider) -> some View {
        let isSaved = apiKeyStore.savedProviders.contains(provider)
        let draft = apiKeyDrafts[provider] ?? ""
        let trimmedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(provider.apiKeyDisplayName)
                        .font(.subheadline.weight(.medium))
                    if isSaved {
                        Label("Saved", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                SecureField(
                    isSaved ? "Replace API Key" : "Paste API Key",
                    text: apiKeyDraftBinding(for: provider)
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }

            if !trimmedDraft.isEmpty {
                Button("Save") {
                    saveAPIKey(trimmedDraft, for: provider)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else if isSaved {
                Button("Clear", role: .destructive) {
                    clearAPIKey(for: provider)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func apiKeyDraftBinding(for provider: AIProvider) -> Binding<String> {
        Binding(
            get: {
                apiKeyDrafts[provider] ?? ""
            },
            set: { updatedValue in
                apiKeyDrafts[provider] = updatedValue
            }
        )
    }

    private func saveAPIKey(_ key: String, for provider: AIProvider) {
        do {
            try apiKeyStore.save(key, for: provider)
            apiKeyDrafts[provider] = ""
            apiKeyStatusMessage = "Saved \(provider.apiKeyDisplayName) key in Keychain."
        } catch {
            apiKeyStatusMessage = error.localizedDescription
        }
    }

    private func clearAPIKey(for provider: AIProvider) {
        do {
            try apiKeyStore.clear(for: provider)
            apiKeyDrafts[provider] = ""
            apiKeyStatusMessage = "Removed \(provider.apiKeyDisplayName) key from Keychain."
        } catch {
            apiKeyStatusMessage = error.localizedDescription
        }
    }

    @ViewBuilder
    private var connectionStatusView: some View {
        switch checker.status {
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
        let savedConnection = server.savedConnection()
        serverAddress = savedConnection?.endpoint.absoluteString ?? ""
        serverToken = savedConnection?.token ?? ""
        hasLoadedConnection = true
    }

    private func saveAndCheck() {
        checker.saveAndCheck(
            address: serverAddress,
            token: serverToken,
            server: server
        ) {
            dialogs.send(.dismiss)
        }
    }
}

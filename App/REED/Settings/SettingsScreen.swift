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
    @State private var address = ""
    @State private var token = ""
    @State private var check = ConnectionCheck.editing
    @State private var digestSettings = DigestSettings()
    @AppStorage(ReaderAppearance.lineSideKey) private var lineSide = ReadingLineSide.left

    var body: some View {
        NavigationStack {
            Form {
                switch pane {
                case .library:
                    Section {
                        Picker("Reading Line Handle", selection: $lineSide) {
                            ForEach(ReadingLineSide.allCases) { Text($0.name).tag($0) }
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
                        TextField("https://", text: $address)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Token", text: $token)
                    } header: {
                        Text("Server")
                    } footer: {
                        status
                    }
                    .disabled(check == .checking)
                case .digest:
                    DigestSettingsSections(settings: $digestSettings)
                }
            }
            .navigationTitle(pane == .library ? "Settings" : "Digest")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") {
                        dialogs.send(.dismiss)
                    }
                    .tint(.primary)
                }
                if pane == .library {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", systemImage: "checkmark", action: saveAndCheck).disabled(check == .checking)
                    }
                }
            }
        }
        .onAppear {
            switch pane {
            case .library:
                let connection = server.savedConnection()
                address = connection?.endpoint.absoluteString ?? ""
                token = connection?.token ?? ""
            case .digest:
                if let folder = library.cloudFolder {
                    digestSettings = DigestSettings.load(from: folder)
                }
            }
        }
        .onChange(of: digestSettings) {
            guard let folder = library.cloudFolder else {
                return
            }
            try? digestSettings.save(to: folder)
        }
        .onChange(of: address) {
            check = check.send(.edited)
        }
        .onChange(of: token) {
            check = check.send(.edited)
        }
    }

    @ViewBuilder
    private var status: some View {
        switch check {
        case .editing: EmptyView()
        case .checking: ProgressView().progressViewStyle(GraySpinner())
        case .connected: Label("Connected", systemImage: "checkmark.circle")
        case let .failed(message):
            Text(message)
        }
    }

    private func saveAndCheck() {
        let connection: ServerConnection
        do {
            connection = try ServerConnection(address: address, token: token)
        } catch {
            check = check.send(.saveFailed(error.localizedDescription))
            return
        }
        check = .checking
        Task {
            do {
                try await server.port.check(connection: connection)
                try server.save(connection)
                check = check.send(.checkPassed)
                dialogs.send(.dismiss)
            } catch {
                check = check.send(.checkFailed(error.localizedDescription))
            }
        }
    }
}

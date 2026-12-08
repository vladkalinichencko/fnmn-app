import REEDCore
import QuickLook
import SwiftUI

@main
struct REEDApp: App {
    @State private var library: LibraryModel
    @State private var server: ServerLink
    @State private var imports: ImportJobs
    @State private var digests: DigestModel

    init() {
        let library = LibraryModel()
        let server = ServerLink()
        _library = State(initialValue: library)
        _server = State(initialValue: server)
        _imports = State(initialValue: ImportJobs(library: library, server: server))
        _digests = State(initialValue: DigestModel())
        ReaderAppearance.makeSpeedProfiles()
    }

    var body: some Scene {
        WindowGroup {
            WindowRoot()
                .environment(library)
                .environment(server)
                .environment(imports)
                .environment(digests)
                .tint(Tokens.accent)
        }
    }
}

private struct WindowRoot: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(DigestModel.self) private var digests
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigation = WindowNavigation()
    @State private var dialogs = LibraryDialogs()
    @State private var widgetRefresh: Task<Void, Never>?

    var body: some View {
        Group {
            switch library.phase {
            case .loading:
                Loading()
            case let .failed(message):
                ContentUnavailableView {
                    Label("Library unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await library.load() } }
                }
            case .needsFolder:
                LibraryFolderScreen()
            case .ready:
                AppShell()
            }
        }
        .progressViewStyle(GraySpinner())
        .environment(navigation)
        .environment(dialogs)
        .quickLookPreview(
            Binding(
                get: { library.previewedOriginal },
                set: { updatedURL in
                    if updatedURL == nil {
                        library.closePreview()
                    }
                }
            )
        )
        .task { await library.load() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                Task {
                    await library.saveProgress()
                    await digests.settle()
                }
            case .active where library.phase == .ready:
                takeSharedItems()
                Task {
                    await library.syncWithOtherDevices()
                }
            default: break
            }
        }
        .onChange(of: library.phase) { _, phase in
            guard phase == .ready else {
                return
            }
            takeSharedItems()
            navigation.showPending(phase: phase) {
                continuedRoute()
            }
        }
        .onChange(of: library.phase) { _, phase in
            guard phase == .ready, !navigation.pendingItems.isEmpty else {
                return
            }
            navigation.tab = .library
            navigation.library = navigation.pendingItems
            navigation.pendingItems = []
        }
        .task { await WidgetSnapshotBuilder.refresh(library: library, digests: digests) }
        .onChange(of: library.snapshot) { scheduleWidgetRefresh() }
        .onChange(of: library.progress) { scheduleWidgetRefresh() }
        .onChange(of: digests.current?.id) { scheduleWidgetRefresh() }
        .onChange(of: scenePhase) {
            guard scenePhase == .background else {
                return
            }
            Task { await WidgetSnapshotBuilder.refresh(library: library, digests: digests) }
        }
        .task(id: DigestSyncTrigger(phase: library.phase, cloudFolder: library.cloudFolder, scenePhase: scenePhase)) {
            guard library.phase == .ready, scenePhase == .active else {
                return
            }
            await digests.sync(folder: library.cloudFolder)
        }
        .onOpenURL { incomingURL in
            if incomingURL.scheme == "reed", incomingURL.host == "continue" {
                navigation.pending = .continueReading
                navigation.showPending(phase: library.phase) {
                    continuedRoute()
                }
            } else if incomingURL.scheme == "reed", incomingURL.host == "digest" {
                navigation.tab = .digest
                if let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
                   let postID = components.queryItems?.first(where: { $0.name == "post" })?.value,
                   !postID.isEmpty {
                    navigation.digestPost = postID
                }
            } else if incomingURL.scheme == "reed", incomingURL.host == "item",
                      let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
                      let itemID = components.queryItems?.first(where: { $0.name == "id" })?.value,
                      !itemID.isEmpty {
                let startPiece = components.queryItems?.first { $0.name == "piece" }?.value.flatMap(Int.init)
                let startSeconds = components.queryItems?.first { $0.name == "seconds" }?.value.flatMap(Double.init)
                if library.phase == .ready {
                    navigation.show(.item(itemID, piece: startPiece, seconds: startSeconds))
                } else {
                    navigation.pendingItems.append(.item(itemID, piece: startPiece, seconds: startSeconds))
                }
            } else if let sharedURL = CaptureHandoff.sharedURL(from: incomingURL) {
                dialogs.send(.addLink(sharedURL.absoluteString))
            }
        }
        .alert(
            library.failure?.title ?? "Something went wrong",
            isPresented: Binding(
                get: { library.failure != nil },
                set: { isPresented in
                    if !isPresented {
                        library.dismissFailure()
                    }
                }
            )
        ) {
            Button("OK") {
                library.dismissFailure()
            }
        } message: {
            Text(library.failure?.message ?? "")
        }
    }

    private func scheduleWidgetRefresh() {
        widgetRefresh?.cancel()
        widgetRefresh = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else {
                return
            }
            await WidgetSnapshotBuilder.refresh(library: library, digests: digests)
        }
    }

    private func takeSharedItems() {
        guard let inbox = CaptureInbox() else {
            return
        }

        for entry in inbox.take() {
            switch entry {
            case let .link(sharedURL):
                imports.send(.submit(.link(sharedURL), id: UUID()))
            case let .file(sharedFileURL):
                imports.send(.submit(.file(sharedFileURL), id: UUID()))
            }
        }
    }

    private func continuedRoute() -> Route? {
        guard let continuedItemID = library.snapshot.continuedID(library.progress) else {
            return nil
        }
        return .item(continuedItemID)
    }
}

private struct DigestSyncTrigger: Equatable {
    let phase: LibraryPhase
    let cloudFolder: URL?
    let scenePhase: ScenePhase
}

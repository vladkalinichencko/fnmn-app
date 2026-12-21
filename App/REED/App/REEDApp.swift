import REEDCore
import QuickLook
import SwiftUI
import REEDDesignSystem

@MainActor @Observable
final class AppLifecycleCoordinator {
    private let library: LibraryModel
    private let imports: ImportJobs
    private let importCheck = SyncPass()
    @ObservationIgnored private var hasStartedLoad = false
    @ObservationIgnored private var lastHandledScenePhase: ScenePhase?
    @ObservationIgnored private var widgetRefreshTask: Task<Void, Never>?

    var isCheckingImports: Bool {
        importCheck.isRunning
    }

    init(library: LibraryModel, imports: ImportJobs) {
        self.library = library
        self.imports = imports
    }

    func loadIfNeeded() async {
        guard !hasStartedLoad else {
            return
        }
        hasStartedLoad = true
        await library.load()
        await scheduleWidgetRefresh(after: .zero).value
    }

    func handleScenePhase(_ phase: ScenePhase) {
        guard phase != lastHandledScenePhase else {
            return
        }
        lastHandledScenePhase = phase

        switch phase {
        case .background:
            Task {
                await library.saveProgress()
                scheduleWidgetRefresh(after: .zero)
            }
        case .active where library.phase == .ready:
            takeSharedItems()
            requestSync()
        default:
            break
        }
    }

    func handleLibraryReady() {
        takeSharedItems()
        Task {
            await checkImports()
        }
        scheduleWidgetRefresh()
    }

    func requestSync() {
        Task {
            await sync()
        }
    }

    func sync() async {
        await library.syncWithOtherDevices()
        await checkImports()
    }

    private func checkImports() async {
        await importCheck.run { [imports] in
            await imports.reattachActiveJobs()
        }
    }

    @discardableResult
    func scheduleWidgetRefresh(after delay: Duration = .seconds(2)) -> Task<Void, Never> {
        let previous = widgetRefreshTask
        previous?.cancel()
        let refresh = Task { [library] in
            await previous?.value
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else {
                return
            }
            await WidgetSnapshotBuilder.refresh(library: library)
        }
        widgetRefreshTask = refresh
        return refresh
    }

    func takeSharedItems() {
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
}

@main
struct REEDApp: App {
    @State private var library: LibraryModel
    @State private var server: ServerLink
    @State private var imports: ImportJobs
    @State private var lifecycle: AppLifecycleCoordinator

    init() {
        let library = LibraryModel()
        let server = ServerLink()
        let imports = ImportJobs(library: library, server: server)
        let lifecycle = AppLifecycleCoordinator(library: library, imports: imports)
        _library = State(initialValue: library)
        _server = State(initialValue: server)
        _imports = State(initialValue: imports)
        _lifecycle = State(initialValue: lifecycle)
        ReaderAppearance.makeSpeedProfiles()
    }

    var body: some Scene {
        WindowGroup {
            WindowRoot()
                .environment(library)
                .environment(server)
                .environment(imports)
                .environment(lifecycle)
                .tint(REEDColor.accent)
        }
    }
}

private struct WindowRoot: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(ServerLink.self) private var server
    @Environment(AppLifecycleCoordinator.self) private var lifecycle
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigation = WindowNavigation()
    @State private var dialogs = LibraryDialogs()

    var body: some View {
        Group {
            switch library.phase {
            case .loading:
                REEDLoadingView()
            case let .failed(message):
                ContentUnavailableView {
                    Label("Library unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        Task {
                            await library.load()
                        }
                    }
                }
            case .needsFolder:
                LibraryFolderScreen()
            case .ready:
                AppShell()
            }
        }
        .progressViewStyle(REEDGraySpinner())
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
        .task {
            await lifecycle.loadIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            lifecycle.handleScenePhase(phase)
        }
        .onChange(of: library.phase) { _, phase in
            guard phase == .ready else {
                return
            }
            lifecycle.handleLibraryReady()
            navigation.resolvePending(phase: phase) {
                continuedRoute()
            }
        }
        .onChange(of: library.snapshot) {
            imports.cancelDeletedCards()
            lifecycle.scheduleWidgetRefresh()
        }
        .onChange(of: library.progress) {
            lifecycle.scheduleWidgetRefresh()
        }
        .onOpenURL(perform: handleIncomingURL)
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
            if let issue = library.lastIssue {
                if issue.retryAction == .sync {
                    Button("Retry Sync") {
                        lifecycle.requestSync()
                    }
                }
                Button("Copy Error Details") {
                    UIPasteboard.general.string = issue.developerReport
                }
            }
            Button("OK", role: .cancel) {
                library.dismissFailure()
            }
        } message: {
            Text(library.failure?.message ?? "")
        }
    }

    private func handleIncomingURL(_ incomingURL: URL) {
        if incomingURL.scheme == "reed", incomingURL.host == "inbox" {
            lifecycle.takeSharedItems()
        } else if incomingURL.scheme == "reed", incomingURL.host == "continue" {
            navigation.enqueueContinue(phase: library.phase) {
                continuedRoute()
            }
        } else if incomingURL.scheme == "reed", incomingURL.host == "item",
                  let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
                  let itemID = components.queryItems?.first(where: { $0.name == "id" })?.value,
                  !itemID.isEmpty {
            let startPiece = components.queryItems?.first { $0.name == "piece" }?.value.flatMap(Int.init)
            let startSeconds = components.queryItems?.first { $0.name == "seconds" }?.value.flatMap(Double.init)
            navigation.enqueue(.item(itemID, piece: startPiece, seconds: startSeconds), phase: library.phase)
        } else if incomingURL.scheme == "reed", incomingURL.host == "pair",
                  let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
                  let serverAddress = components.queryItems?.first(where: { $0.name == "server" })?.value,
                  let token = components.queryItems?.first(where: { $0.name == "token" })?.value,
                  let connection = try? ServerConnection(address: serverAddress, token: token) {
            try? server.save(connection)
        } else if let sharedURL = CaptureHandoff.sharedURL(from: incomingURL) {
            dialogs.send(.addLink(sharedURL.absoluteString))
        }
    }

    private func continuedRoute() -> Route? {
        guard let continuedItemID = library.snapshot.continuedID(library.progress) else {
            return nil
        }
        return .item(continuedItemID)
    }
}

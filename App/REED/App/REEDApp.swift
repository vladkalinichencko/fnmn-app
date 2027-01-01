import CorePrimitives
import QuickLook
import REEDCore
import REEDDesignSystem
import SwiftUI

@main
struct REEDApp: App {
    @State private var library: LibraryModel
    @State private var server: ServerLink
    @State private var imports: ImportJobs
    @State private var lifecycle: AppLifecycleCoordinator
    @State private var syncPort: AppSyncPort

    init() {
        let library = LibraryModel()
        let server = ServerLink()
        let imports = ImportJobs(library: library, server: server)
        let lifecycle = AppLifecycleCoordinator(library: library, imports: imports)
        let syncPort = AppSyncPort(
            isCheckingImports: {
                lifecycle.isCheckingImports
            },
            requestSync: {
                lifecycle.requestSync()
            },
            sync: {
                await lifecycle.sync()
            }
        )
        _library = State(initialValue: library)
        _server = State(initialValue: server)
        _imports = State(initialValue: imports)
        _lifecycle = State(initialValue: lifecycle)
        _syncPort = State(initialValue: syncPort)
    }

    var body: some Scene {
        WindowGroup {
            WindowRoot()
                .environment(library)
                .environment(server)
                .environment(imports)
                .environment(lifecycle)
                .environment(syncPort)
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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var navigation = WindowNavigation()
    @State private var dialogs = LibraryDialogs()
    #if DEBUG && targetEnvironment(simulator)
    @State private var qaRouteTask = LatestTask()
    #endif

    var body: some View {
        Group {
            switch library.phase {
            case .loading:
                REEDLoadingView()
            case let .failed(message):
                REEDStateMessage(
                    "Library Unavailable",
                    systemImage: "exclamationmark.triangle",
                    message: message
                ) {
                    Button("Try Again", systemImage: "arrow.clockwise") {
                        library.send(.load)
                    }
                    .reedSystemButton(prominent: true)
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
        .overlay(alignment: .bottom) {
            let clearsTabBar = library.phase == .ready && horizontalSizeClass == .compact && navigation.isAtRoot
            REEDToastOverlay(
                toast: AppToast.shared.current,
                bottomOffset: clearsTabBar ? REEDMetrics.tabBarClearance : 0
            ) {
                AppToast.shared.dismiss()
            }
        }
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
            #if SCROLL_BENCH
            ScrollBenchRunner.startIfRequested(library: library, navigation: navigation, dialogs: dialogs)
            #endif
            #if DEBUG && targetEnvironment(simulator)
            applyLaunchQARouteIfNeeded()
            #endif
        }
        .onChange(of: library.snapshotRevision) {
            imports.cancelDeletedCards()
            lifecycle.scheduleWidgetRefresh()
        }
        .onChange(of: library.progressRevision) {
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
            if let issue = library.lastIssue, issue.retryAction == .sync {
                Button("Retry Sync") {
                    lifecycle.requestSync()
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
        } else if let route = Route(itemURL: incomingURL) {
            navigation.enqueue(route, phase: library.phase)
        } else if incomingURL.scheme == "reed", incomingURL.host == "pair",
                  let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
                  let serverAddress = components.queryItems?.first(where: { $0.name == "server" })?.value,
                  let token = components.queryItems?.first(where: { $0.name == "token" })?.value,
                  let connection = try? ServerConnection(address: serverAddress, token: token) {
            try? server.save(connection)
        } else if let sharedURL = CaptureHandoff.sharedURL(from: incomingURL) {
            dialogs.send(.addLink(sharedURL.absoluteString))
        }
        #if DEBUG && targetEnvironment(simulator)
        if incomingURL.scheme == "reed", incomingURL.host == "qa" {
            handleQARoute(incomingURL)
        }
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private func applyLaunchQARouteIfNeeded() {
        guard let rawRoute = ProcessInfo.processInfo.environment["REED_UI_QA_ROUTE"],
              !rawRoute.isEmpty,
              let qaURL = URL(string: "reed://qa?route=\(rawRoute)") else {
            return
        }
        let delayMs = rawRoute == "continue-delayed" ? 1800 : 200
        qaRouteTask.schedule(after: .milliseconds(delayMs)) {
            if rawRoute == "continue-delayed" {
                navigation.enqueueContinue(phase: library.phase) {
                    continuedRoute()
                }
            } else {
                handleQARoute(qaURL)
            }
        }
    }

    private func handleQARoute(_ incomingURL: URL) {
        let queryItems = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let target = queryItems.first { $0.name == "route" }?.value
        switch target {
        case "library":
            navigation.tab = .library
            navigation.library = []
        case "shelf":
            navigation.tab = .shelf
            navigation.shelf = []
        case "read":
            navigation.tab = .shelf
            navigation.shelf = [.read]
        case "annotations":
            navigation.tab = .shelf
            navigation.shelf = [.annotations]
        case "continue",
             "reader",
             "reader-line",
             "reader-contents",
             "reader-next",
             "reader-note",
             "reader-speed-h",
             "reader-speed-v",
             "reader-speed-h2",
             "reader-speed-v2",
             "reader-speed-bubble":
            if target == "reader-line" {
                UserDefaults.standard.set(true, forKey: ReaderAppearance.lineKey)
                UserDefaults.standard.set(true, forKey: ReaderAppearance.tapAdvanceLineKey)
            }
            navigation.enqueueContinue(phase: library.phase) {
                continuedRoute()
            }
        case "search-list", "search-grid":
            navigation.tab = .library
            navigation.library = []
        case "album":
            if let name = queryItems.first(where: { $0.name == "name" })?.value {
                navigation.tab = .library
                navigation.library = [.album(name)]
            }
        case "settings":
            dialogs.send(.openSettings)
        case "toast-library":
            navigation.tab = .library
            navigation.library = []
            AppToast.shared.show("Already in your library", systemImage: "checkmark.circle", duration: .seconds(8))
        case "toast-library-long":
            navigation.tab = .library
            navigation.library = []
            AppToast.shared.show(
                "Prompt copied. Opening DeepSeek automatically so you can paste it into your chat.",
                systemImage: "doc.on.clipboard",
                duration: .seconds(8)
            )
        case "toast-reader":
            navigation.enqueueContinue(phase: library.phase) {
                continuedRoute()
            }
            AppToast.shared.show("Prompt copied. Paste in Gemini", systemImage: "doc.on.clipboard", duration: .seconds(8))
        default:
            break
        }
    }
    #endif

    private func continuedRoute() -> Route? {
        guard let continuedItemID = library.snapshot.continuedID(library.progress) else {
            return nil
        }
        return .item(continuedItemID)
    }
}

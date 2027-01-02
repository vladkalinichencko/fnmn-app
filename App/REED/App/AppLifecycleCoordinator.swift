import CorePrimitives
import Foundation
import Observation
import REEDCore
import SwiftUI

enum AppLifecycleEvent {
    case scenePhase(ScenePhase)
    case libraryReady
    case requestSync
    case refreshWidgets(after: Duration = .seconds(2))
    case takeSharedItems
}

@MainActor @Observable
final class AppLifecycleCoordinator: AppSyncDriving {
    private let library: LibraryModel
    private let imports: ImportJobs
    private let importCheck = SerialPass()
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

    func send(_ event: AppLifecycleEvent) {
        switch event {
        case let .scenePhase(phase):
            handleScenePhase(phase)
        case .libraryReady:
            handleLibraryReady()
        case .requestSync:
            requestSync()
        case let .refreshWidgets(delay):
            scheduleWidgetRefresh(after: delay)
        case .takeSharedItems:
            takeSharedItems()
        }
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

    @discardableResult
    func sync() async -> Task<Void, Never> {
        await library.syncWithOtherDevices()
        return Task {
            await checkImports()
        }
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

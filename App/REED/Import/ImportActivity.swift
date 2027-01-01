#if !targetEnvironment(macCatalyst)
import BackgroundTasks
#endif
import Foundation
import REEDCore

@MainActor
protocol ImportActivityTask: AnyObject {
    func setTaskCompleted(success: Bool)
    func report(_ step: ImportStep)
}

@MainActor
enum ImportActivity {
    @MainActor
    enum State {
        case idle
        case requested(id: String, title: String, step: ImportStep)
        case running(task: any ImportActivityTask, step: ImportStep)
        case ended(id: String, success: Bool)

        enum Event {
            case adopt(task: any ImportActivityTask, id: String)
            case update(ImportStep)
            case end(success: Bool)
            case submitFailed(id: String)
            case expire(task: any ImportActivityTask)
        }

        func send(_ event: Event) -> State {
            switch event {
            case let .adopt(task, id):
                return adopted(task, id: id)
            case let .update(step):
                return updated(step)
            case let .end(success):
                return ended(success: success)
            case let .submitFailed(id):
                return submissionFailed(id: id)
            case let .expire(task):
                return expired(task)
            }
        }

        private func adopted(_ task: any ImportActivityTask, id: String) -> State {
            switch self {
            case let .requested(current, _, step) where current == id:
                task.report(step)
                return .running(task: task, step: step)
            case let .ended(ended, success) where ended == id:
                task.setTaskCompleted(success: success)
                return .idle
            default:
                task.setTaskCompleted(success: true)
                return self
            }
        }

        private func updated(_ step: ImportStep) -> State {
            switch self {
            case let .requested(id, title, _):
                return .requested(id: id, title: title, step: step)
            case let .running(task, shown):
                guard step != shown else {
                    return self
                }
                task.report(step)
                return .running(task: task, step: step)
            case .idle, .ended:
                return self
            }
        }

        private func ended(success: Bool) -> State {
            switch self {
            case let .running(task, _):
                task.setTaskCompleted(success: success)
                return .idle
            case let .requested(id, _, _):
                return .ended(id: id, success: success)
            case .idle, .ended:
                return .idle
            }
        }

        private func submissionFailed(id: String) -> State {
            guard case let .requested(currentID, _, _) = self, currentID == id else {
                return self
            }
            return .ended(id: id, success: false)
        }

        private func expired(_ task: any ImportActivityTask) -> State {
            task.setTaskCompleted(success: true)
            guard case let .running(bound, _) = self, bound === task else {
                return self
            }
            return .idle
        }
    }

    @MainActor
    private final class StateStore {
        var current = State.idle
    }

    private static let stateStore = StateStore()

    static var state: State {
        stateStore.current
    }

    static func start(title: String, step: ImportStep) {
        stateStore.current = stateStore.current.send(.end(success: true))
        let id = "local.reed.reader.import.\(UUID().uuidString)"
        guard request(id: id, title: title, step: step) else {
            return
        }
        stateStore.current = .requested(id: id, title: title, step: step)
    }

    static func update(_ step: ImportStep) {
        stateStore.current = stateStore.current.send(.update(step))
    }

    static func end(success: Bool) {
        stateStore.current = stateStore.current.send(.end(success: success))
    }

    private static func request(id: String, title: String, step: ImportStep) -> Bool {
        #if targetEnvironment(macCatalyst)
        let task = MacImportActivityTask(title: title)
        Task { @MainActor in
            stateStore.current = stateStore.current.send(.adopt(task: task, id: id))
        }
        return true
        #else
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
            MainActor.assumeIsolated {
                adopt(task, id: id)
            }
        }
        guard registered else {
            return false
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: step.text)
        request.strategy = .fail
        Task {
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } catch {
                stateStore.current = stateStore.current.send(.submitFailed(id: id))
            }
        }
        return true
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    private static func adopt(_ task: BGTask, id: String) {
        guard let task = task as? BGContinuedProcessingTask else {
            return
        }
        task.expirationHandler = { [weak task] in
            Task { @MainActor in
                guard let task else {
                    return
                }
                stateStore.current = stateStore.current.send(.expire(task: task))
            }
        }
        stateStore.current = stateStore.current.send(.adopt(task: task, id: id))
    }
    #endif
}

#if targetEnvironment(macCatalyst)
@MainActor
private final class MacImportActivityTask: ImportActivityTask {
    private var token: (any NSObjectProtocol)?

    init(title: String) {
        token = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "REED import: \(title)"
        )
    }

    func report(_ step: ImportStep) {
    }

    func setTaskCompleted(success: Bool) {
        guard let active = token else {
            return
        }
        token = nil
        ProcessInfo.processInfo.endActivity(active)
    }
}
#else
extension BGContinuedProcessingTask: ImportActivityTask {
    func report(_ step: ImportStep) {
        progress.totalUnitCount = 100
        progress.completedUnitCount = Int64((step.fraction ?? 0) * 100)
        updateTitle(title, subtitle: step.text)
    }
}
#endif

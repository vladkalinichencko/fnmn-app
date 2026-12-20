import Foundation

public func serverReduce(
    _ state: ServerState,
    _ action: ServerAction
) -> ServerState {
    var next = state

    switch action {
    case let .refreshRequested(requestID):
        next.serverPhase = .refreshing(
            requestID: requestID,
            previous: state.serverPhase.snapshot
        )

    case let .refreshSucceeded(requestID, snapshot):
        guard case let .refreshing(activeID, _) = state.serverPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        if snapshot.isLocalHealthy {
            next.serverPhase = .running(snapshot)
        } else {
            next.serverPhase = .offline(snapshot)
        }

    case let .refreshFailed(requestID, error):
        guard case let .refreshing(activeID, previous) = state.serverPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.serverPhase = .failed(
            error,
            retryAction: .refresh,
            previous: previous
        )

    case let .lifecycleRequested(lifecycle, requestID):
        next.serverPhase = .changing(
            lifecycle,
            requestID: requestID,
            previous: state.serverPhase.snapshot
        )

    case let .lifecycleSucceeded(requestID, nextRefreshID):
        guard case let .changing(_, activeID, previous) = state.serverPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.serverPhase = .refreshing(
            requestID: nextRefreshID,
            previous: previous
        )

    case let .lifecycleFailed(requestID, error):
        guard case let .changing(lifecycle, activeID, previous) = state.serverPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.serverPhase = .failed(
            error,
            retryAction: lifecycle.retryAction,
            previous: previous
        )

    case let .websiteDraftChanged(draft):
        next.websiteDraft = draft
        if case .failed = state.websiteSubmitPhase {
            next.websiteSubmitPhase = .idle
        }

    case let .collectionDraftChanged(collection):
        next.collectionDraft = collection

    case let .submitWebsiteRequested(requestID):
        switch WebsiteURLValidator.validate(state.websiteDraft) {
        case let .success(validURL):
            next.websiteSubmitPhase = .submitting(
                requestID: requestID,
                url: validURL.absoluteString
            )
        case let .failure(validationError):
            next.websiteSubmitPhase = .failed(
                validationError,
                url: state.websiteDraft,
                collection: state.collectionDraft
            )
        }

    case let .submitWebsiteSucceeded(requestID, job):
        guard case let .submitting(activeID, _) = state.websiteSubmitPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.websiteSubmitPhase = .idle
        next.websiteDraft = ""
        next.jobs = upsertJob(job, into: state.jobs)

    case let .submitWebsiteFailed(requestID, error):
        guard case let .submitting(activeID, url) = state.websiteSubmitPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.websiteSubmitPhase = .failed(
            error,
            url: url,
            collection: state.collectionDraft
        )

    case let .importFileRequested(requestID, fileURL):
        next.fileImportPhase = .importing(
            requestID: requestID,
            fileName: fileURL.lastPathComponent
        )

    case let .importFileSucceeded(requestID, job):
        guard case let .importing(activeID, _) = state.fileImportPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.fileImportPhase = .idle
        next.jobs = upsertJob(job, into: state.jobs)

    case let .importFileFailed(requestID, fileURL, error):
        guard case let .importing(activeID, _) = state.fileImportPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.fileImportPhase = .failed(error, fileURL: fileURL)

    case let .diskJobsLoaded(loaded):
        next.jobs = mergeDiskJobs(loaded, into: state.jobs)

    case let .jobPolled(updated):
        guard state.jobs.first(where: { $0.id == updated.id })?.phase.needsPolling == true else {
            return state
        }
        next.jobs = upsertJob(updated, into: state.jobs)

    case let .jobPollFailed(jobID, error):
        if let index = state.jobs.firstIndex(where: { $0.id == jobID }) {
            let existing = state.jobs[index]
            if existing.phase.needsPolling {
                next.jobs[index] = existing.withPhase(
                    .failed(error, warnings: existing.phase.warnings)
                )
            }
        }

    case let .retryJobRequested(jobID, requestID):
        if let index = state.jobs.firstIndex(where: { $0.id == jobID }) {
            let existing = state.jobs[index]
            if existing.source.canRetry {
                next.jobs[index] = existing.withPhase(.retrying(requestID: requestID))
            }
        }

    case let .retryJobSucceeded(oldJobID, requestID, replacement):
        guard let index = state.jobs.firstIndex(where: { $0.id == oldJobID }) else {
            return state
        }
        guard case let .retrying(activeID) = state.jobs[index].phase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        var updatedJobs = state.jobs
        updatedJobs.remove(at: index)
        next.jobs = upsertJob(replacement, into: updatedJobs)

    case let .retryJobFailed(jobID, requestID, error):
        guard let index = state.jobs.firstIndex(where: { $0.id == jobID }) else {
            return state
        }
        guard case let .retrying(activeID) = state.jobs[index].phase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        let existing = state.jobs[index]
        next.jobs[index] = existing.withPhase(
            .failed(error, warnings: existing.phase.warnings)
        )

    case let .noticeShown(id, message):
        next.noticePhase = .info(id: id, message: message)

    case let .noticeFailed(error, retryAction):
        next.noticePhase = .failed(error, retryAction: retryAction)

    case let .noticeDismissed(id):
        if let targetID = id {
            if case let .info(currentID, _) = state.noticePhase {
                if currentID == targetID {
                    next.noticePhase = .none
                }
            }
        } else {
            next.noticePhase = .none
        }
    }

    return next
}

private func upsertJob(
    _ incoming: ServerJob,
    into current: [ServerJob]
) -> [ServerJob] {
    var updated = current
    if let index = updated.firstIndex(where: { $0.id == incoming.id }) {
        let merged = incoming.mergingSource(from: updated[index])
        updated[index] = merged
    } else {
        updated.insert(incoming, at: 0)
    }
    return sortedJobs(updated)
}

private func mergeDiskJobs(
    _ diskJobs: [ServerJob],
    into current: [ServerJob]
) -> [ServerJob] {
    var byID: [String: ServerJob] = [:]
    let incomingIDs = Set(diskJobs.map(\.id))
    for job in current {
        if case .retrying = job.phase {
            byID[job.id] = job
        } else if incomingIDs.contains(job.id) {
            byID[job.id] = job
        }
    }
    for diskJob in diskJobs {
        if let existing = byID[diskJob.id] {
            if case .retrying = existing.phase {
                continue
            }
            byID[diskJob.id] = diskJob.mergingSource(from: existing)
        } else {
            byID[diskJob.id] = diskJob
        }
    }
    return sortedJobs(Array(byID.values))
}

private func sortedJobs(_ jobs: [ServerJob]) -> [ServerJob] {
    let sorted = jobs.sorted { lhs, rhs in
        let lhsRank = phaseSortRank(lhs.phase)
        let rhsRank = phaseSortRank(rhs.phase)
        if lhsRank != rhsRank {
            return lhsRank < rhsRank
        }
        if lhs.updatedAt != rhs.updatedAt {
            return lhs.updatedAt > rhs.updatedAt
        }
        return lhs.id < rhs.id
    }
    return Array(sorted.prefix(20))
}

private func phaseSortRank(_ phase: JobPhase) -> Int {
    switch phase {
    case .running:
        return 0
    case .retrying:
        return 1
    case .queued:
        return 2
    case .failed, .succeeded:
        return 3
    }
}

public enum ServerSelectors {
    public static func activeJobs(in state: ServerState) -> [ServerJob] {
        state.jobs.filter { $0.phase.isActive }
    }

    public static func visibleJobs(in state: ServerState) -> [ServerJob] {
        state.jobs.filter { job in
            switch job.phase {
            case .running, .retrying, .queued, .failed:
                return true
            case .succeeded:
                return false
            }
        }
    }

    public static func pollingJobIDs(in state: ServerState) -> [String] {
        state.jobs.filter { $0.phase.needsPolling }.map { $0.id }
    }

    public static func menuBarSymbolName(for state: ServerState) -> String {
        switch state.serverPhase {
        case .changing:
            return "arrow.triangle.2.circlepath"
        case .refreshing:
            if activeJobs(in: state).isEmpty {
                return "arrow.triangle.2.circlepath"
            }
            return "arrow.down.circle.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        case .offline:
            return "bolt.slash.circle"
        case .idle:
            return "server.rack"
        case .running:
            if !activeJobs(in: state).isEmpty {
                return "arrow.down.circle.fill"
            }
            if state.jobs.contains(where: { $0.phase.diagnosticError != nil }) {
                return "exclamationmark.circle.fill"
            }
            return "server.rack"
        }
    }

    public static func statusTitle(for state: ServerState) -> String {
        switch state.serverPhase {
        case .idle:
            return "Checking"
        case .refreshing:
            return "Checking..."
        case .running:
            return "Running"
        case .offline:
            return "Offline"
        case let .changing(action, _, _):
            return action.progressLabel
        case .failed:
            return "Attention Needed"
        }
    }

    public static func jobsSummary(in state: ServerState) -> String? {
        var runningCount = 0
        var queuedCount = 0
        for job in state.jobs {
            switch job.phase {
            case .running, .retrying:
                runningCount += 1
            case .queued:
                queuedCount += 1
            case .succeeded, .failed:
                break
            }
        }
        if runningCount > 0, queuedCount > 0 {
            return "\(runningCount) active, \(queuedCount) queued"
        }
        if runningCount > 0 {
            return "\(runningCount) active"
        }
        if queuedCount > 0 {
            return "\(queuedCount) queued"
        }
        return nil
    }

    public static func preferredAddress(for state: ServerState) -> String? {
        state.serverPhase.snapshot?.preferredAddress
    }

    public static func canStartServer(in state: ServerState) -> Bool {
        switch state.serverPhase {
        case .offline:
            return true
        case .failed:
            return true
        case .idle:
            return true
        case .running:
            return false
        case .refreshing:
            return false
        case .changing:
            return false
        }
    }

    public static func canStopServer(in state: ServerState) -> Bool {
        switch state.serverPhase {
        case .running:
            return true
        case .failed:
            return true
        case .idle:
            return false
        case .offline:
            return false
        case .refreshing:
            return false
        case .changing:
            return false
        }
    }

    public static func canRestartServer(in state: ServerState) -> Bool {
        switch state.serverPhase {
        case .running:
            return true
        case .failed:
            return true
        case .idle:
            return false
        case .offline:
            return false
        case .refreshing:
            return false
        case .changing:
            return false
        }
    }

    public static func canSubmitWebsite(in state: ServerState) -> Bool {
        if case .submitting = state.websiteSubmitPhase {
            return false
        }
        return !state.websiteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func canImportFile(in state: ServerState) -> Bool {
        if case .importing = state.fileImportPhase {
            return false
        }
        return true
    }

    public static func parsedFolders(from collectionDraft: String) -> [String] {
        let trimmed = collectionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return []
        }
        return [trimmed]
    }
}

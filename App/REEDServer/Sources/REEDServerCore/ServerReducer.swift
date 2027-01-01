import Foundation

public func serverReduce(
    _ state: ServerState,
    _ action: ServerAction
) -> ServerState {
    var next = state

    if let healthAction = action.healthAction {
        ServerHealthNode.reduce(&next.serverPhase, action: healthAction)
        return next
    }

    if let submissionAction = action.submissionAction {
        var submission = ServerSubmissionNode.State(
            websiteDraft: next.websiteDraft,
            collectionDraft: next.collectionDraft,
            websiteSubmitPhase: next.websiteSubmitPhase,
            fileImportPhase: next.fileImportPhase
        )
        let acceptedJob = ServerSubmissionNode.reduceWithOutput(&submission, action: submissionAction)
        next.websiteDraft = submission.websiteDraft
        next.collectionDraft = submission.collectionDraft
        next.websiteSubmitPhase = submission.websiteSubmitPhase
        next.fileImportPhase = submission.fileImportPhase
        if let acceptedJob {
            ServerJobsNode.reduce(&next.jobs, action: .upserted(acceptedJob))
        }
        return next
    }

    if let jobsAction = action.jobsAction {
        ServerJobsNode.reduce(&next.jobs, action: jobsAction)
        return next
    }

    if let credentialAction = action.credentialAction {
        if let signal = ServerCredentialsNode.reduceWithSignal(&next.credentialPhase, action: credentialAction) {
            var notice = ServerNoticeNode.State(
                noticePhase: next.noticePhase,
                launchAtLogin: next.launchAtLogin
            )
            ServerNoticeNode.reduce(&notice, action: .failed(error: signal.error, retryAction: signal.retryAction))
            next.noticePhase = notice.noticePhase
        }
        return next
    }

    if let noticeAction = action.noticeAction {
        var notice = ServerNoticeNode.State(
            noticePhase: next.noticePhase,
            launchAtLogin: next.launchAtLogin
        )
        ServerNoticeNode.reduce(&notice, action: noticeAction)
        next.noticePhase = notice.noticePhase
        next.launchAtLogin = notice.launchAtLogin
    }

    return next
}

private extension ServerAction {
    var healthAction: ServerHealthNode.Action? {
        switch self {
        case let .refreshRequested(requestID):
            return .refreshRequested(requestID: requestID)
        case let .refreshSucceeded(requestID, snapshot):
            return .refreshSucceeded(requestID: requestID, snapshot: snapshot)
        case let .refreshFailed(requestID, error):
            return .refreshFailed(requestID: requestID, error: error)
        case let .lifecycleRequested(lifecycle, requestID):
            return .lifecycleRequested(lifecycle, requestID: requestID)
        case let .lifecycleStepChanged(step, requestID):
            return .lifecycleStepChanged(step, requestID: requestID)
        case let .lifecycleSucceeded(requestID, nextRefreshID):
            return .lifecycleSucceeded(requestID: requestID, nextRefreshID: nextRefreshID)
        case let .lifecycleFailed(requestID, error):
            return .lifecycleFailed(requestID: requestID, error: error)
        default:
            return nil
        }
    }

    var submissionAction: ServerSubmissionNode.Action? {
        switch self {
        case let .websiteDraftChanged(draft):
            return .websiteDraftChanged(draft)
        case let .collectionDraftChanged(collection):
            return .collectionDraftChanged(collection)
        case let .submitWebsiteRequested(requestID):
            return .submitWebsiteRequested(requestID: requestID)
        case let .submitWebsiteSucceeded(requestID, job):
            return .submitWebsiteSucceeded(requestID: requestID, job: job)
        case let .submitWebsiteFailed(requestID, error):
            return .submitWebsiteFailed(requestID: requestID, error: error)
        case let .importFileRequested(requestID, fileURL):
            return .importFileRequested(requestID: requestID, fileURL: fileURL)
        case let .importFileSucceeded(requestID, job):
            return .importFileSucceeded(requestID: requestID, job: job)
        case let .importFileFailed(requestID, fileURL, error):
            return .importFileFailed(requestID: requestID, fileURL: fileURL, error: error)
        default:
            return nil
        }
    }

    var jobsAction: ServerJobsNode.Action? {
        switch self {
        case let .diskJobsLoaded(loaded):
            return .diskJobsLoaded(loaded)
        case .failedJobsCleared:
            return .failedJobsCleared
        case let .retryJobRequested(jobID, requestID):
            return .retryRequested(jobID: jobID, requestID: requestID)
        case let .retryJobSucceeded(oldJobID, requestID, replacement):
            return .retrySucceeded(oldJobID: oldJobID, requestID: requestID, replacement: replacement)
        case let .retryJobFailed(jobID, requestID, error):
            return .retryFailed(jobID: jobID, requestID: requestID, error: error)
        default:
            return nil
        }
    }

    var credentialAction: ServerCredentialsNode.Action? {
        switch self {
        case let .revealTokenRequested(requestID):
            return .revealRequested(requestID: requestID)
        case let .revealTokenSucceeded(requestID, token):
            return .revealSucceeded(requestID: requestID, token: token)
        case let .revealTokenFailed(requestID, error):
            return .revealFailed(requestID: requestID, error: error)
        case .tokenHidden:
            return .hidden
        case .tokenRotationRequested:
            return .rotationRequested
        case .tokenRotationCancelled:
            return .rotationCancelled
        case let .tokenRotationConfirmed(requestID):
            return .rotationConfirmed(requestID: requestID)
        case let .tokenRotationSucceeded(requestID):
            return .rotationSucceeded(requestID: requestID)
        case let .tokenRotationFailed(requestID, error):
            return .rotationFailed(requestID: requestID, error: error)
        default:
            return nil
        }
    }

    var noticeAction: ServerNoticeNode.Action? {
        switch self {
        case let .launchAtLoginUpdated(status):
            return .launchAtLoginUpdated(status)
        case let .launchAtLoginFailed(error):
            return .launchAtLoginFailed(error: error)
        case let .noticeShown(id, message):
            return .shown(id: id, message: message)
        case let .noticeFailed(error, retryAction):
            return .failed(error: error, retryAction: retryAction)
        case let .noticeDismissed(id):
            return .dismissed(id: id)
        default:
            return nil
        }
    }
}

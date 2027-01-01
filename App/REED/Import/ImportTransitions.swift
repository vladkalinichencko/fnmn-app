import CorePrimitives
import Foundation
import REEDCore

extension ImportJob {
    enum Action {
        case placed(itemID: String)
        case assignedServerJob(String)
        case progressed(ImportStep)
        case duplicated(itemID: String)
        case failed(UserFacingIssue)
        case stopWaiting
        case retry
    }

    static func reduce(_ job: inout ImportJob, action: Action) {
        switch action {
        case let .placed(itemID):
            guard case let .preparing(currentStep, _, serverJobID) = job.phase else {
                return
            }
            job.phase = .preparing(currentStep, on: .card(itemID), serverJobID: serverJobID)

        case let .assignedServerJob(serverJobID):
            switch job.phase {
            case let .preparing(currentStep, place, _):
                job.phase = .preparing(currentStep, on: place, serverJobID: serverJobID)
            case let .failed(issue, place, _):
                job.phase = .failed(issue, on: place, serverJobID: serverJobID)
            case let .stopped(place, _):
                job.phase = .stopped(on: place, serverJobID: serverJobID)
            case .duplicate:
                break
            }

        case let .progressed(nextStep):
            guard case let .preparing(_, place, serverJobID) = job.phase else {
                return
            }
            job.phase = .preparing(nextStep, on: place, serverJobID: serverJobID)

        case let .duplicated(itemID):
            guard job.isPreparing else {
                return
            }
            job.phase = .duplicate(itemID: itemID)

        case let .failed(issue):
            guard case let .preparing(_, place, serverJobID) = job.phase else {
                return
            }
            job.phase = .failed(issue, on: place, serverJobID: serverJobID)

        case .stopWaiting:
            guard case let .preparing(_, place, serverJobID) = job.phase else {
                return
            }
            job.phase = .stopped(on: place, serverJobID: serverJobID)

        case .retry:
            switch job.phase {
            case let .failed(_, place, serverJobID), let .stopped(place, serverJobID):
                let nextStep: ImportStep = serverJobID != nil ? .resuming : job.input.firstStep
                job.phase = .preparing(nextStep, on: place, serverJobID: serverJobID)
                if case let .serverJob(remote, itemID) = job.input,
                   remote.kind == "import" || remote.kind == "captions",
                   let address = remote.url, let url = URL(string: address),
                   CaptureRoute.source(for: url) != nil {
                    let input: ImportJob.Input = remote.kind == "captions"
                        ? .retryCaptions(itemID: itemID, url: url)
                        : .refresh(itemID: itemID, url: url)
                    job = ImportJob(id: job.id, input: input, phase: job.phase)
                }
            case .preparing, .duplicate:
                break
            }
        }
    }
}

enum ImportQueue: FeatureReducer {
    static func reduce(_ jobs: inout [ImportJob], action: ImportAction) {
        func updateJob(_ jobID: UUID, action jobAction: ImportJob.Action) {
            guard let index = jobs.firstIndex(where: { $0.id == jobID }) else {
                return
            }
            ImportJob.reduce(&jobs[index], action: jobAction)
        }

        switch action {
        case let .submit(input, jobID):
            let initialJob = ImportJob(
                id: jobID,
                input: input,
                phase: .preparing(input.firstStep, on: input.place, serverJobID: nil)
            )
            jobs.insert(initialJob, at: 0)

        case let .attach(serverJob, itemID, jobID):
            jobs.insert(makeAttachedJob(serverJob, itemID: itemID, jobID: jobID), at: 0)

        case let .placed(jobID, itemID):
            updateJob(jobID, action: .placed(itemID: itemID))

        case let .assignedServerJob(jobID, serverJobID):
            updateJob(jobID, action: .assignedServerJob(serverJobID))

        case let .progressed(jobID, nextStep):
            updateJob(jobID, action: .progressed(nextStep))

        case let .duplicated(jobID, itemID):
            updateJob(jobID, action: .duplicated(itemID: itemID))
            jobs.removeAll { $0.id != jobID && $0.duplicateItemID == itemID }

        case let .finished(jobID):
            jobs.removeAll { job in
                job.id == jobID && job.isPreparing
            }

        case let .failed(jobID, issue):
            updateJob(jobID, action: .failed(issue))

        case let .stopWaiting(jobID):
            updateJob(jobID, action: .stopWaiting)

        case let .cancelOnServer(jobID), let .dismiss(jobID):
            jobs.removeAll { job in
                job.id == jobID
            }

        case let .retry(jobID):
            updateJob(jobID, action: .retry)

        case let .deleted(itemID):
            jobs.removeAll { job in
                job.itemID == itemID
            }
        }
    }

    private static func makeAttachedJob(
        _ serverJob: ServerJob,
        itemID: String,
        jobID: UUID
    ) -> ImportJob {
        let place = ImportJob.Place.card(itemID)
        let attachedPhase: ImportJob.Phase
        if serverJob.phase == .failed || serverJob.error != nil {
            let summary = serverJob.error ?? "Companion could not complete this import."
            let issue = UserFacingIssue.from(
                code: serverJob.errorCode,
                message: summary,
                detail: serverJob.errorDetail ?? summary,
                retryAction: serverJob.kind == "captions" ? .captions : .importJob
            )
            attachedPhase = .failed(issue, on: place, serverJobID: serverJob.id)
        } else {
            attachedPhase = .preparing(serverJob.step, on: place, serverJobID: serverJob.id)
        }
        return ImportJob(
            id: jobID,
            input: .serverJob(serverJob, itemID: itemID),
            phase: attachedPhase
        )
    }
}

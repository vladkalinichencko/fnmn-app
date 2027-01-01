import CorePrimitives
import Foundation
import struct REEDCore.UserFacingIssue

extension ServerCoordinator {
    public func updateWebsiteDraft(_ draft: String) {
        apply(.websiteDraftChanged(draft))
    }

    public func updateCollectionDraft(_ collection: String) {
        apply(.collectionDraftChanged(collection))
    }

    public func submitWebsite() {
        let requestID = makeID()
        let folders = ServerSelectors.parsedFolders(from: state.collectionDraft)
        apply(.submitWebsiteRequested(requestID: requestID))
        guard case let .submitting(activeID, urlString) = state.websiteSubmitPhase else {
            return
        }
        guard activeID == requestID else {
            return
        }
        guard let url = URL(string: urlString) else {
            return
        }

        submitWebsiteTask.replace { [weak self] in
            guard let self else {
                return
            }
            do {
                let job = try await self.port.submitWebsite(url: url, folders: folders)
                self.apply(.submitWebsiteSucceeded(requestID: requestID, job: job))
            } catch is CancellationError {
                return
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not submit website to REED server."
                )
                self.apply(.submitWebsiteFailed(requestID: requestID, error: diagnostic))
            }
        }
    }

    public func retryWebsiteSubmit() {
        if case let .failed(_, url, collection) = state.websiteSubmitPhase {
            apply(.websiteDraftChanged(url))
            apply(.collectionDraftChanged(collection))
        }
        submitWebsite()
    }

    public func importFile(at fileURL: URL) {
        let requestID = makeID()
        apply(.importFileRequested(requestID: requestID, fileURL: fileURL))
        importFileTask.replace { [weak self] in
            guard let self else {
                return
            }
            do {
                let job = try await self.port.importFile(at: fileURL)
                self.apply(.importFileSucceeded(requestID: requestID, job: job))
            } catch is CancellationError {
                return
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not import '\(fileURL.lastPathComponent)'."
                )
                self.apply(.importFileFailed(requestID: requestID, fileURL: fileURL, error: diagnostic))
            }
        }
    }

    public func retryFileImport() {
        guard case let .failed(_, fileURL) = state.fileImportPhase else {
            return
        }
        importFile(at: fileURL)
    }

    public func retryJob(id: String) {
        guard let job = state.jobs.first(where: { $0.id == id }) else {
            return
        }
        guard job.source.canRetry else {
            return
        }
        let requestID = makeID()
        apply(.retryJobRequested(jobID: id, requestID: requestID))
        let retrySlot = retryJobTasks[id] ?? LatestTask()
        retryJobTasks[id] = retrySlot
        retrySlot.replace { [weak self] in
            guard let self else {
                return
            }
            defer {
                if self.retryJobTasks[id] === retrySlot && !Task.isCancelled {
                    self.retryJobTasks[id] = nil
                }
            }
            do {
                let replacement: ServerJob
                switch job.source {
                case let .website(urlString, folders):
                    switch WebsiteURLValidator.validate(urlString) {
                    case let .success(validURL):
                        replacement = try await self.port.submitWebsite(url: validURL, folders: folders)
                    case let .failure(validationError):
                        self.apply(.retryJobFailed(jobID: id, requestID: requestID, error: validationError))
                        return
                    }
                case let .localFile(fileURL):
                    replacement = try await self.port.importFile(at: fileURL)
                case .remoteFile, .other:
                    return
                }
                self.apply(
                    .retryJobSucceeded(
                        oldJobID: id,
                        requestID: requestID,
                        replacement: replacement
                    )
                )
            } catch is CancellationError {
                return
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not retry '\(job.title)'."
                )
                self.apply(.retryJobFailed(jobID: id, requestID: requestID, error: diagnostic))
            }
        }
    }

    public func pollActiveJobsOnce() async {
        let requestID = makeID()
        latestJobRequest = requestID
        let previous = state.jobs
        guard let jobs = await port.listDiskJobs(),
              !Task.isCancelled, latestJobRequest == requestID, state.jobs == previous else {
            return
        }
        apply(.diskJobsLoaded(jobs))
    }

    public func cancelJob(id: String) {
        Task { [weak self] in
            guard let self else {
                return
            }
            do {
                try await self.port.cancelJob(id: id)
                self.refresh()
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not cancel job."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .openServerLogs))
            }
        }
    }

    public func clearFailedJobs() {
        let failedIDs = ServerSelectors.failedJobs(in: state).map(\.id)
        guard !failedIDs.isEmpty else {
            return
        }
        apply(.failedJobsCleared)
        Task { [weak self] in
            guard let self else {
                return
            }
            var firstError: UserFacingIssue?
            for id in failedIDs {
                do {
                    try await self.port.cancelJob(id: id)
                } catch {
                    if firstError == nil {
                        firstError = ServerControlError.from(
                            error,
                            fallbackSummary: "Could not clear failed jobs."
                        )
                    }
                }
            }
            if let firstError {
                self.apply(.noticeFailed(error: firstError, retryAction: nil))
            }
            self.refresh()
        }
    }
}

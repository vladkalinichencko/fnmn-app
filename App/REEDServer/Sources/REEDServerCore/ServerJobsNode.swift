import CorePrimitives
import Foundation
import struct REEDCore.UserFacingIssue

public enum ServerJobsNode: FeatureReducer {
    public enum Action: Equatable, Sendable {
        case upserted(ServerJob)
        case diskJobsLoaded([ServerJob])
        case failedJobsCleared
        case retryRequested(jobID: String, requestID: UUID)
        case retrySucceeded(oldJobID: String, requestID: UUID, replacement: ServerJob)
        case retryFailed(jobID: String, requestID: UUID, error: UserFacingIssue)
    }

    public static func reduce(_ state: inout [ServerJob], action: Action) {
        switch action {
        case let .upserted(job):
            state = upsert(job, into: state)

        case let .diskJobsLoaded(loaded):
            state = mergeDiskJobs(loaded, into: state)

        case .failedJobsCleared:
            state = state.filter { job in
                if case .failed = job.phase {
                    return false
                }
                return true
            }

        case let .retryRequested(jobID, requestID):
            if let index = state.firstIndex(where: { $0.id == jobID }),
               state[index].source.canRetry {
                state[index] = state[index].withPhase(.retrying(requestID: requestID))
            }

        case let .retrySucceeded(oldJobID, requestID, replacement):
            guard let index = state.firstIndex(where: { $0.id == oldJobID }),
                  case let .retrying(activeID) = state[index].phase,
                  activeID == requestID else {
                return
            }
            state.remove(at: index)
            state = upsert(replacement, into: state)

        case let .retryFailed(jobID, requestID, error):
            guard let index = state.firstIndex(where: { $0.id == jobID }),
                  case let .retrying(activeID) = state[index].phase,
                  activeID == requestID else {
                return
            }
            let existing = state[index]
            state[index] = existing.withPhase(
                .failed(error, warnings: existing.phase.warnings)
            )
        }
    }

    private static func upsert(_ incoming: ServerJob, into current: [ServerJob]) -> [ServerJob] {
        var updated = current
        if let index = updated.firstIndex(where: { $0.id == incoming.id }) {
            updated[index] = incoming.mergingSource(from: updated[index])
        } else {
            updated.insert(incoming, at: 0)
        }
        return sortedJobs(updated)
    }

    private static func mergeDiskJobs(_ diskJobs: [ServerJob], into current: [ServerJob]) -> [ServerJob] {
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

    private static func sortedJobs(_ jobs: [ServerJob]) -> [ServerJob] {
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
        var remainingHistory = 20
        return sorted.filter { job in
            if case .succeeded = job.phase {
                remainingHistory -= 1
                return remainingHistory >= 0
            }
            return true
        }
    }

    private static func phaseSortRank(_ phase: JobPhase) -> Int {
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
}

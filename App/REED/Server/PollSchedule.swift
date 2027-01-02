import Foundation
import REEDCore

struct PollSchedule {
    let pollStep: Duration
    let maxWait: Duration
    private var stallDeadline: ContinuousClock.Instant
    private var backoffSteps = 1
    private var reconnectSteps = 1

    init(
        pollStep: Duration,
        maxWait: Duration,
        now: ContinuousClock.Instant = .now
    ) {
        self.pollStep = pollStep
        self.maxWait = maxWait
        self.stallDeadline = now + maxWait
    }

    func ensureNotStalled(
        for job: ServerJob,
        now: ContinuousClock.Instant = .now
    ) throws {
        if !job.isQueuedForWork, now >= stallDeadline {
            throw ServerError.timedOut
        }
    }

    func pollDelay(
        for job: ServerJob,
        now: ContinuousClock.Instant = .now
    ) -> Duration {
        let nextInterval = pollStep * backoffSteps
        if job.isQueuedForWork {
            return nextInterval
        }
        return min(nextInterval, max(.zero, stallDeadline - now))
    }

    mutating func recordPoll(
        previous: ServerJob,
        updated: ServerJob,
        now: ContinuousClock.Instant = .now
    ) throws {
        reconnectSteps = 1
        if updated.advanced(from: previous) {
            stallDeadline = now + maxWait
            backoffSteps = 1
        } else if updated.isQueuedForWork {
            stallDeadline = now + maxWait
            backoffSteps = min(backoffSteps + 1, 5)
        } else {
            backoffSteps = min(backoffSteps + 1, 5)
            if updated.isWaiting, now >= stallDeadline {
                throw ServerError.timedOut
            }
        }
    }

    mutating func reconnectDelay(
        after error: any Error,
        now: ContinuousClock.Instant = .now
    ) throws -> Duration {
        if now >= stallDeadline {
            throw error
        }
        let reconnectDelay = min(pollStep * reconnectSteps, .seconds(30))
        let remaining = max(.zero, stallDeadline - now)
        reconnectSteps = min(reconnectSteps * 2, 30)
        return min(reconnectDelay, remaining)
    }
}

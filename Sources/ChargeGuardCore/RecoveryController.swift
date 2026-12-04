import Foundation

// This module schedules simulated attempts only. No executor or hardware API.
public enum RecoveryOperation: String, Encodable, Sendable {
    case restoreAdapter, restoreSystem
}
public struct RecoveryRequest: Equatable, Sendable {
    public let operation: RecoveryOperation
    public let inhibitCharging: Bool
    public init(operation: RecoveryOperation, inhibitCharging: Bool = false) {
        self.operation = operation
        self.inhibitCharging = inhibitCharging
    }
    public init?(decision: PolicyDecision) {
        guard decision.intent == .restoreAdapter, !decision.executionAuthorized else { return nil }
        self.init(operation: .restoreAdapter, inhibitCharging: decision.thermal.inhibitRequired)
    }
}
public enum RecoveryStatus: String, Encodable, Sendable {
    case idle, awaitingConfirmation, backoff, completed, fault
}
public enum RecoveryReason: String, Encodable, Sendable {
    case idle, dispatched, waiting, retryScheduled, backingOff, confirmed
    case exhausted, invalidClock, conflictingRequest, faultLatched, alreadyCompleted
    case simulationUnavailable
}
public struct RecoveryAttempt: Encodable, Equatable, Sendable {
    public let id: Int
    public let operation: RecoveryOperation
    public let inhibitCharging: Bool
    public let number: Int
}
public enum RecoveryOutcome: String, Sendable {
    case confirmed, failed
}
public struct RecoveryFeedback: Sendable {
    public let attemptID: Int
    public let operation: RecoveryOperation
    public let outcome: RecoveryOutcome
    public init(attemptID: Int, operation: RecoveryOperation, outcome: RecoveryOutcome) {
        self.attemptID = attemptID
        self.operation = operation
        self.outcome = outcome
    }
}

public struct RecoveryMemory: Encodable, Equatable, Sendable {
    public fileprivate(set) var status: RecoveryStatus = .idle
    public fileprivate(set) var operation: RecoveryOperation?
    public fileprivate(set) var attempts = 0
    public fileprivate(set) var sequence = 0
    public fileprivate(set) var attemptID: Int?
    public fileprivate(set) var deadline: TimeInterval?
    public fileprivate(set) var retryAt: TimeInterval?
    public fileprivate(set) var lastNow: TimeInterval?
    public fileprivate(set) var inhibitCharging = false
    public init() {}
}

public struct RecoveryDecision: Encodable, Equatable, Sendable {
    public let reason: RecoveryReason
    public let dispatch: RecoveryAttempt?
    public let nextMemory: RecoveryMemory
    public let executionAuthorized = false
}

public enum RecoveryController {
    public static let maximumAttempts = 3
    public static let attemptTimeout: TimeInterval = 5
    public static let initialBackoff: TimeInterval = 2

    // The caller must own one in-memory simulation session and pass nextMemory.
    // Feedback is explicit simulated acknowledgement, never inferred from SOC.
    public static func advance(request: RecoveryRequest?, memory: RecoveryMemory = .init(),
                               now: TimeInterval, feedback: RecoveryFeedback? = nil,
                               simulationAllowed: Bool = false) -> RecoveryDecision {
        var state = memory
        func result(_ reason: RecoveryReason, _ dispatch: RecoveryAttempt? = nil) -> RecoveryDecision {
            .init(reason: reason, dispatch: dispatch, nextMemory: state)
        }
        func fault(_ reason: RecoveryReason) -> RecoveryDecision {
            state.status = .fault
            state.deadline = nil
            state.retryAt = nil
            return result(reason)
        }
        // No dispatch on real/unsupported session. Keep outstanding state as fault,
        // rather than silently acknowledging or replaying a simulated request.
        guard simulationAllowed else {
            if state.status != .idle || request != nil { return fault(.simulationUnavailable) }
            return result(.simulationUnavailable)
        }
        guard state.status != .fault else { return result(.faultLatched) }
        guard now.isFinite, now >= 0, state.lastNow.map({ now >= $0 }) ?? true else {
            return fault(.invalidClock)
        }
        state.lastNow = now
        if let request {
            state.inhibitCharging = state.inhibitCharging || request.inhibitCharging
            if let operation = state.operation, operation != request.operation {
                return fault(.conflictingRequest)
            }
        }
        func dispatch() -> RecoveryDecision {
            guard let operation = state.operation, state.attempts < maximumAttempts,
                  state.sequence < Int.max else { return fault(.exhausted) }
            let deadline = now + attemptTimeout
            guard deadline.isFinite, deadline > now else { return fault(.invalidClock) }
            state.attempts += 1
            state.sequence += 1
            state.attemptID = state.sequence
            state.deadline = deadline
            state.retryAt = nil
            state.status = .awaitingConfirmation
            return result(.dispatched, .init(id: state.sequence, operation: operation,
                inhibitCharging: state.inhibitCharging, number: state.attempts))
        }
        func failed() -> RecoveryDecision {
            guard state.attempts < maximumAttempts else { return fault(.exhausted) }
            let delay = initialBackoff * Double(1 << (state.attempts - 1))
            let retryAt = now + delay
            guard retryAt.isFinite, retryAt > now else { return fault(.invalidClock) }
            state.status = .backoff
            state.deadline = nil
            state.retryAt = retryAt
            return result(.retryScheduled)
        }

        switch state.status {
        case .idle:
            guard let request else { return result(.idle) }
            state.operation = request.operation
            return dispatch()
        case .awaitingConfirmation:
            guard let deadline = state.deadline else { return fault(.invalidClock) }
            // Deadline wins over late feedback, including at exact boundary.
            if now >= deadline { return failed() }
            if let feedback, feedback.attemptID == state.attemptID,
               feedback.operation == state.operation {
                if feedback.outcome == .failed { return failed() }
                state.status = .completed
                state.deadline = nil
                return result(.confirmed)
            }
            return result(.waiting)
        case .backoff:
            guard let retryAt = state.retryAt else { return fault(.invalidClock) }
            return now >= retryAt ? dispatch() : result(.backingOff)
        case .completed:
            guard request == nil else { return result(.alreadyCompleted) }
            let sequence = state.sequence
            state = RecoveryMemory()
            state.sequence = sequence
            state.lastNow = now
            return result(.idle)
        case .fault:
            return result(.faultLatched)
        }
    }
}

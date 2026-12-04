import Foundation
import ChargeGuardIPC

public enum RegistrationStatus: String, Encodable, Sendable {
    case notRegistered, requiresApproval, enabled, notFound, unknown
}
public enum RegistrationAction: String, Encodable, Sendable {
    case none, registerMock, unregisterMock, probeMock
}
public enum HelperLifecycleStatus: String, Encodable, Sendable {
    case unavailable, notRegistered, approvalRequired, checking, mockReady, incompatible, unhealthy, fault
}
public enum LifecycleReason: String, Encodable, Sendable {
    case observation, explicitMockRequest, registrationPending, approvalRequired
    case probeRequested, probePending, probeSucceeded, probeFailed, probeTimedOut
    case retryDeferred, retryExhausted, incompatibleVersion, staleProbe, invalidClock
    case faultLatched, registrationChanged, simulationRequired, unsafeRemoval, alreadyRegistered
}

// Host-owned observations, never taken directly from IPC request payload.
public struct HelperProbe: Sendable {
    public let attemptID: Int
    public let version: Int
    public let reachable: Bool
    public init(attemptID: Int, version: Int, reachable: Bool) {
        self.attemptID = attemptID; self.version = version; self.reachable = reachable
    }
}
public struct LifecycleMemory: Encodable, Equatable, Sendable {
    public fileprivate(set) var registration: RegistrationStatus = .unknown
    public fileprivate(set) var status: HelperLifecycleStatus = .unavailable
    public fileprivate(set) var sequence = 0
    public fileprivate(set) var attempts = 0
    public fileprivate(set) var pendingProbe: Int?
    public fileprivate(set) var deadline: TimeInterval?
    public fileprivate(set) var retryAt: TimeInterval?
    public fileprivate(set) var lastNow: TimeInterval?
    public fileprivate(set) var lastHealthyAt: TimeInterval?
    public fileprivate(set) var pendingRegistration: RegistrationAction = .none
    public init() {}
}
public enum LifecycleEvent: Sendable {
    case observe(RegistrationStatus)
    case requestRegistration
    case requestRemoval
    case checkHealth
    case probe(HelperProbe)
    case tick
}

public struct LifecycleDecision: Encodable, Equatable, Sendable {
    public let reason: LifecycleReason
    public let action: RegistrationAction
    public let probeID: Int?
    public let nextMemory: LifecycleMemory
    public let simulated: Bool
    public let registrationAuthorized = false
    public let executionAuthorized = false
}

public enum HelperLifecycle {
    public static let probeTimeout: TimeInterval = 5
    public static let maxProbeAttempts = 3
    public static let healthValidity: TimeInterval = 30

    // Pure state machine. Registration/unregistration actions are mock only.
    // The caller owns time and observations; no automatic timers or OS changes.
    public static func advance(_ event: LifecycleEvent, memory: LifecycleMemory = .init(),
                               now: TimeInterval, simulationAllowed: Bool = false) -> LifecycleDecision {
        var state = memory
        func output(_ reason: LifecycleReason, action: RegistrationAction = .none,
                    probeID: Int? = nil) -> LifecycleDecision {
            .init(reason: reason, action: action, probeID: probeID, nextMemory: state, simulated: simulationAllowed)
        }
        func clearHealth() {
            state.pendingProbe = nil
            state.deadline = nil
            state.retryAt = nil
            state.attempts = 0
            state.lastHealthyAt = nil
        }
        func fault(_ reason: LifecycleReason) -> LifecycleDecision {
            clearHealth()
            state.pendingRegistration = .none
            state.status = .fault
            return output(reason)
        }
        guard state.status != .fault else { return output(.faultLatched) }
        guard now.isFinite, now >= 0, state.lastNow.map({ now >= $0 }) ?? true else {
            return fault(.invalidClock)
        }
        state.lastNow = now
        // Never carry a simulated ready state into a non-simulation evaluation.
        if !simulationAllowed {
            let sequence = state.sequence
            state = LifecycleMemory()
            state.sequence = sequence
            state.lastNow = now
            if case .observe(let registration) = event {
                state.registration = registration
                switch registration {
                case .notRegistered: state.status = .notRegistered
                case .requiresApproval: state.status = .approvalRequired
                default: state.status = .unavailable
                }
                return output(.observation)
            }
            return output(.simulationRequired)
        }

        func startProbe() -> LifecycleDecision {
            guard state.registration == .enabled, state.pendingRegistration == .none else {
                return output(.registrationPending)
            }
            guard state.pendingProbe == nil else { return output(.probePending) }
            if let retryAt = state.retryAt, now < retryAt { return output(.retryDeferred) }
            guard state.attempts < maxProbeAttempts, state.sequence < Int.max else {
                return fault(.retryExhausted)
            }
            let deadline = now + probeTimeout
            guard deadline.isFinite, deadline > now else { return fault(.invalidClock) }
            state.sequence += 1
            state.attempts += 1
            state.pendingProbe = state.sequence
            state.deadline = deadline
            state.retryAt = nil
            state.lastHealthyAt = nil
            state.status = .checking
            return output(.probeRequested, action: .probeMock, probeID: state.sequence)
        }
        func failed(_ reason: LifecycleReason) -> LifecycleDecision {
            state.pendingProbe = nil
            state.deadline = nil
            state.lastHealthyAt = nil
            guard state.attempts < maxProbeAttempts else { return fault(.retryExhausted) }
            let next = now + Double(1 << state.attempts)
            guard next.isFinite, next > now else { return fault(.invalidClock) }
            state.retryAt = next
            state.status = .unhealthy
            return output(reason)
        }

        switch event {
        case .observe(let registration):
            let changed = state.registration != registration
            state.registration = registration
            if changed { clearHealth() }
            // Registration completion requires observed OS-like status, not
            // a successful return from the mock register action.
            if state.pendingRegistration == .registerMock &&
                (registration == .enabled || registration == .requiresApproval) {
                state.pendingRegistration = .none
            }
            if state.pendingRegistration == .unregisterMock && registration == .notRegistered {
                state.pendingRegistration = .none
            }
            switch registration {
            case .notRegistered: state.status = .notRegistered
            case .requiresApproval: state.status = .approvalRequired
            case .notFound, .unknown: state.status = .unavailable
            case .enabled:
                if changed { state.status = .checking }
            }
            return output(changed ? .registrationChanged : .observation)
        case .requestRegistration:
            guard state.pendingRegistration == .none else { return output(.registrationPending) }
            guard state.registration == .notRegistered else {
                return output(state.registration == .requiresApproval ? .approvalRequired : .alreadyRegistered)
            }
            state.pendingRegistration = .registerMock
            return output(.explicitMockRequest, action: .registerMock)
        case .requestRemoval:
            guard state.pendingRegistration == .none else { return output(.registrationPending) }
            // No actual removal/restore contract exists yet. Limit removal to
            // simulated registered service without pending probe.
            guard state.pendingProbe == nil,
                  state.registration == .enabled || state.registration == .requiresApproval else {
                return output(.unsafeRemoval)
            }
            clearHealth()
            state.status = .unavailable
            state.pendingRegistration = .unregisterMock
            return output(.explicitMockRequest, action: .unregisterMock)
        case .probe(let probe):
            guard state.registration == .enabled, state.pendingRegistration == .none,
                  let id = state.pendingProbe, id == probe.attemptID,
                  let deadline = state.deadline else { return output(.staleProbe) }
            guard now < deadline else { return failed(.probeTimedOut) }
            guard probe.reachable else { return failed(.probeFailed) }
            clearHealth()
            guard probe.version == IPCProtocol.version else {
                state.status = .incompatible
                return output(.incompatibleVersion)
            }
            state.lastHealthyAt = now
            state.status = .mockReady
            return output(.probeSucceeded)
        case .checkHealth, .tick:
            guard state.registration == .enabled, state.pendingRegistration == .none else {
                return output(.registrationPending)
            }
            if let deadline = state.deadline {
                return now >= deadline ? failed(.probeTimedOut) : output(.probePending)
            }
            if state.status == .incompatible { return output(.incompatibleVersion) }
            if let healthy = state.lastHealthyAt, now - healthy < healthValidity {
                return output(.observation)
            }
            return startProbe()
        }
    }
}

// Deterministic mock registration adapter. Approval is a separate observation.
public struct MockServiceManager: Sendable {
    public private(set) var status: RegistrationStatus
    public init(status: RegistrationStatus = .notRegistered) { self.status = status }
    public mutating func apply(_ decision: LifecycleDecision) {
        guard decision.simulated, !decision.registrationAuthorized, !decision.executionAuthorized else { return }
        switch decision.action {
        case .registerMock:
            if status == .notRegistered { status = .requiresApproval }
        case .unregisterMock:
            if status == .enabled || status == .requiresApproval { status = .notRegistered }
        default: break
        }
    }
    public mutating func approve() {
        if status == .requiresApproval { status = .enabled }
    }
    public mutating func revoke() {
        if status == .enabled { status = .requiresApproval }
    }
}

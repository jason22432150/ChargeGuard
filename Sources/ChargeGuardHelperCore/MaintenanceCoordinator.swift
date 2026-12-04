import Foundation
import ChargeGuardIPC

// Candidate metadata, not a signed package or a filesystem manifest.
// Build numbers are monotonic within one product lineage.
public struct InstallationManifest: Equatable, Sendable {
    public let build: Int
    public let protocolVersion: Int
    public let settingsSchema: Int
    public let minimumMacOSMajor: Int
    public init(build: Int, protocolVersion: Int = 1, settingsSchema: Int = 1,
                minimumMacOSMajor: Int = 13) {
        self.build = build
        self.protocolVersion = protocolVersion
        self.settingsSchema = settingsSchema
        self.minimumMacOSMajor = minimumMacOSMajor
    }
    public func isCompatible(macOSMajor: Int) -> Bool {
        build > 0 && protocolVersion == IPCProtocol.version && settingsSchema == 1 &&
            minimumMacOSMajor >= 13 && macOSMajor >= minimumMacOSMajor
    }
}

public enum MaintenanceKind: String, Encodable, Sendable {
    case install, update, remove
}
public enum MaintenanceAction: String, Encodable, Sendable {
    case none, installMock, updateMock, removeMock
}
public enum MaintenancePhase: String, Encodable, Sendable {
    case idle, awaitingAcknowledgement, awaitingObservation, completed, reviewRequired
}
public enum MaintenanceReason: String, Encodable, Sendable {
    case requested, simulationRequired, busy, reviewRequired, invalidClock
    case unsafePreflight, staleObservation, incompatibleManifest, invalidVersionTransition
    case wrongFeedback, waiting, acknowledgementTimeout, operationFailed
    case observationTimeout, observationMismatch, verified, interrupted
}

// Host-owned scripted observation, not a native launchd or hardware proof.
// No checkpoint is necessary but NOT sufficient to prove real hardware safety.
public struct MaintenanceObservation: Sendable {
    public let acquiredAt: TimeInterval
    public let registration: RegistrationStatus
    public let installed: InstallationManifest?
    public let serviceStopped: Bool
    public let ownership: OwnershipStatus
    public let hasCheckpoint: Bool
    public let macOSMajor: Int
    public init(acquiredAt: TimeInterval, registration: RegistrationStatus,
                installed: InstallationManifest?, serviceStopped: Bool,
                ownership: OwnershipStatus, hasCheckpoint: Bool, macOSMajor: Int) {
        self.acquiredAt = acquiredAt; self.registration = registration
        self.installed = installed; self.serviceStopped = serviceStopped
        self.ownership = ownership; self.hasCheckpoint = hasCheckpoint; self.macOSMajor = macOSMajor
    }
    fileprivate var quiescent: Bool {
        serviceStopped && ownership == .idle && !hasCheckpoint
    }
}

public struct MaintenanceFeedback: Sendable {
    public let id: Int
    public let kind: MaintenanceKind
    public let succeeded: Bool
    public init(id: Int, kind: MaintenanceKind, succeeded: Bool) {
        self.id = id; self.kind = kind; self.succeeded = succeeded
    }
}

public struct MaintenanceMemory: Sendable {
    public fileprivate(set) var phase: MaintenancePhase = .idle
    public fileprivate(set) var sequence = 0
    public fileprivate(set) var kind: MaintenanceKind?
    public fileprivate(set) var previous: InstallationManifest?
    public fileprivate(set) var target: InstallationManifest?
    public fileprivate(set) var deadline: TimeInterval?
    public fileprivate(set) var acknowledgedAt: TimeInterval?
    public fileprivate(set) var lastNow: TimeInterval?
    public fileprivate(set) var observationWatermark: TimeInterval?
    public init() {}
}
public enum MaintenanceEvent: Sendable {
    case request(MaintenanceKind, target: InstallationManifest?, observation: MaintenanceObservation)
    case acknowledge(MaintenanceFeedback)
    case observe(MaintenanceObservation)
    case tick, abort
}
public struct MaintenanceDecision: Sendable {
    public let reason: MaintenanceReason
    public let action: MaintenanceAction
    public let transactionID: Int?
    public let nextMemory: MaintenanceMemory
    // Diagnostic candidate only, never a rollback command.
    public let rollbackCandidate: InstallationManifest?
    public let registrationAuthorized = false
    public let executionAuthorized = false
    public let filesystemMutationAuthorized = false
}

public enum MaintenanceCoordinator {
    public static let observationValidity: TimeInterval = 15
    public static let acknowledgementTimeout: TimeInterval = 10
    public static let verificationTimeout: TimeInterval = 15

    // Pure mock plan. Caller serializes all events and prevents new owners
    // during maintenance. This is not an exclusive reservation across modules.
    public static func advance(_ event: MaintenanceEvent, memory: MaintenanceMemory = .init(),
                               now: TimeInterval, simulationAllowed: Bool = false) -> MaintenanceDecision {
        var state = memory
        func result(_ reason: MaintenanceReason, action: MaintenanceAction = .none,
                    transactionID: Int? = nil) -> MaintenanceDecision {
            .init(reason: reason, action: action, transactionID: transactionID, nextMemory: state,
                  rollbackCandidate: state.phase == .reviewRequired && state.kind == .update ? state.previous : nil)
        }
        func fault(_ reason: MaintenanceReason) -> MaintenanceDecision {
            state.phase = .reviewRequired
            state.deadline = nil
            return result(reason)
        }
        guard state.phase != .reviewRequired else { return result(.reviewRequired) }
        guard now.isFinite, now >= 0, state.lastNow.map({ now >= $0 }) ?? true else {
            return fault(.invalidClock)
        }
        state.lastNow = now
        guard simulationAllowed else {
            if state.phase == .awaitingAcknowledgement || state.phase == .awaitingObservation {
                return fault(.simulationRequired)
            }
            return result(.simulationRequired)
        }
        if let deadline = state.deadline, now >= deadline {
            return fault(state.phase == .awaitingAcknowledgement ? .acknowledgementTimeout : .observationTimeout)
        }
        func fresh(_ observation: MaintenanceObservation) -> Bool {
            guard observation.acquiredAt.isFinite, observation.acquiredAt >= 0,
                  observation.acquiredAt <= now, now - observation.acquiredAt < observationValidity,
                  state.observationWatermark.map({ observation.acquiredAt > $0 }) ?? true else { return false }
            state.observationWatermark = observation.acquiredAt
            return true
        }
        func setDeadline(_ delay: TimeInterval) -> Bool {
            let value = now + delay
            guard value.isFinite, value > now else { return false }
            state.deadline = value
            return true
        }
        switch event {
        case let .request(kind, target, observation):
            guard state.phase == .idle || state.phase == .completed else { return result(.busy) }
            guard fresh(observation) else { return result(.staleObservation) }
            guard observation.quiescent else { return result(.unsafePreflight) }
            let current = observation.installed
            // Unknown registration is never treated as not installed.
            if kind == .install {
                guard observation.registration == .notRegistered, current == nil else {
                    return result(.unsafePreflight)
                }
            } else {
                guard current != nil,
                      observation.registration == .enabled || observation.registration == .requiresApproval
                else { return result(.unsafePreflight) }
            }
            if let current, !current.isCompatible(macOSMajor: observation.macOSMajor) {
                return result(.incompatibleManifest)
            }
            switch kind {
            case .install, .update:
                guard let target, target.isCompatible(macOSMajor: observation.macOSMajor) else {
                    return result(.incompatibleManifest)
                }
                if let current, target.build <= current.build { return result(.invalidVersionTransition) }
            case .remove:
                guard target == nil else { return result(.invalidVersionTransition) }
            }
            guard state.sequence < Int.max, setDeadline(acknowledgementTimeout) else { return fault(.invalidClock) }
            state.sequence += 1
            state.kind = kind
            state.previous = current
            state.target = target
            state.acknowledgedAt = nil
            state.phase = .awaitingAcknowledgement
            let action: MaintenanceAction = kind == .install ? .installMock : kind == .update ? .updateMock : .removeMock
            return result(.requested, action: action, transactionID: state.sequence)
        case .acknowledge(let feedback):
            guard state.phase == .awaitingAcknowledgement,
                  feedback.id == state.sequence, feedback.kind == state.kind else { return result(.wrongFeedback) }
            guard feedback.succeeded else { return fault(.operationFailed) }
            guard setDeadline(verificationTimeout) else { return fault(.invalidClock) }
            state.acknowledgedAt = now
            state.phase = .awaitingObservation
            return result(.waiting)
        case .observe(let observation):
            guard fresh(observation) else { return result(.staleObservation) }
            let pending = state.phase == .awaitingAcknowledgement || state.phase == .awaitingObservation
            if pending && !observation.quiescent { return fault(.unsafePreflight) }
            guard state.phase == .awaitingObservation, let ack = state.acknowledgedAt,
                  observation.acquiredAt > ack else { return result(.waiting) }
            let matches: Bool
            if state.kind == .remove {
                matches = observation.registration == .notRegistered && observation.installed == nil
            } else {
                matches = (observation.registration == .enabled || observation.registration == .requiresApproval) &&
                    observation.installed == state.target &&
                    observation.installed?.isCompatible(macOSMajor: observation.macOSMajor) == true
            }
            guard matches else { return fault(.observationMismatch) }
            state.phase = .completed
            state.deadline = nil
            return result(.verified)
        case .abort:
            return fault(.interrupted)
        case .tick:
            return result(.waiting)
        }
    }
}

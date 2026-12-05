#if os(macOS)
import Foundation
import ChargeGuardCore

public struct RuntimeServiceObservation: Sendable {
    public let acquiredAt: TimeInterval
    public let registration: RegistrationStatus
    public let installed: InstallationManifest?
    public let stopped: Bool
    public let macOSMajor: Int

    public init(acquiredAt: TimeInterval, registration: RegistrationStatus,
                installed: InstallationManifest?, stopped: Bool, macOSMajor: Int) {
        self.acquiredAt = acquiredAt
        self.registration = registration
        self.installed = installed
        self.stopped = stopped
        self.macOSMajor = macOSMajor
    }

    fileprivate var ready: Bool {
        registration == .enabled && !stopped &&
            installed?.isCompatible(macOSMajor: macOSMajor) == true
    }
}

public enum RuntimeError: Error, Equatable, Sendable {
    case simulationRequired, reviewRequired, maintenanceActive, serviceUnavailable
    case invalidObservation, invalidSession, operationOutstanding, invalidFeedback
    case policyFault, operationFailed, operationTimeout
}
public struct RuntimeSnapshot: Encodable, Sendable {
    public let ownership: OwnershipSnapshot
    public let maintenance: MaintenancePhase
    public let reviewRequired: Bool
    public let pendingOperation: UUID?
    public let executionAuthorized = false
    public let replayAllowed = false
}
public struct RuntimePolicyResult: Sendable {
    // Diagnostic policy proposal only; prepared is the sole mock dispatch.
    public let decision: SafetyDecision
    public let prepared: JournalRecord?
    public let executionAuthorized = false
}

// A single instance owns the child coordinators and the fixture directory.
// All events are serialized here. No named IPC, real executor, scheduler,
// native console monitor or production service is started.
public final class HelperRuntimeCoordinator: @unchecked Sendable {
    public static let serviceValidity: TimeInterval = 15
    private let lock = NSLock()
    private let control: ControlSessionCoordinator
    private let simulationAllowed: Bool
    private var maintenance = MaintenanceMemory()
    private var policy = SafetyMemory()
    private var owner: OwnerSession?
    private var service: RuntimeServiceObservation?
    private var serviceWatermark: TimeInterval?
    private var pending: JournalRecord?
    private var recoveryAttempt: RecoveryAttempt?
    private var lastVerified: JournalRecord?
    private var faulted = false

    public init(directoryURL: URL, simulationAllowed: Bool = false) throws {
        control = try ControlSessionCoordinator(directoryURL: directoryURL, simulationAllowed: simulationAllowed)
        self.simulationAllowed = simulationAllowed
        faulted = control.snapshot().status == .reviewRequired
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private var maintenanceActive: Bool {
        maintenance.phase == .awaitingAcknowledgement || maintenance.phase == .awaitingObservation
    }

    private func revoke(_ now: TimeInterval) {
        faulted = true
        if maintenanceActive {
            maintenance = MaintenanceCoordinator.advance(.abort, memory: maintenance, now: now,
                                                         simulationAllowed: simulationAllowed).nextMemory
        }
        _ = try? control.serviceUnavailable(now: now)
        owner = nil
    }

    private func reconcileOwner() {
        let state = control.snapshot()
        if state.status != .owned {
            owner = nil
            if state.status == .reviewRequired || pending != nil { faulted = true }
            if !faulted { policy = .init() }
        }
    }

    // Every time-bearing entry checks the shared ownership clock, service
    // evidence expiry, maintenance deadline and outstanding operation deadline.
    private func advanceTime(_ now: TimeInterval) throws {
        do {
            _ = try control.tick(now: now)
            try control.validateCheckpoint()
        }
        catch { revoke(now); throw error }
        reconcileOwner()
        if let service, now - service.acquiredAt >= Self.serviceValidity {
            self.service = nil
            if owner != nil || maintenanceActive { revoke(now) }
        }
        if maintenanceActive {
            let d = MaintenanceCoordinator.advance(.tick, memory: maintenance, now: now,
                                                   simulationAllowed: simulationAllowed)
            maintenance = d.nextMemory
            if maintenance.phase == .reviewRequired { revoke(now) }
        }
        if let pending {
            let expired = pending.phase == .prepared
                ? now - pending.preparedAt >= OperationJournal.acknowledgementTimeout
                : now - (pending.acknowledgedAt ?? now) >= OperationJournal.observationTimeout
            if expired && !faulted {
                // Keep the last persisted uncertain checkpoint; never invent a
                // failure acknowledgement or issue a second command.
                revoke(now)
                throw RuntimeError.operationTimeout
            }
        }
    }

    private func requireAvailable() throws {
        guard simulationAllowed else { throw RuntimeError.simulationRequired }
        guard !faulted else { throw RuntimeError.reviewRequired }
        guard !maintenanceActive else { throw RuntimeError.maintenanceActive }
        guard service?.ready == true else { throw RuntimeError.serviceUnavailable }
    }

    private func validate(_ session: OwnerSession, now: TimeInterval) throws {
        try advanceTime(now)
        try requireAvailable()
        guard owner == session, control.snapshot().status == .owned else { throw RuntimeError.invalidSession }
    }

    public func snapshot() -> RuntimeSnapshot {
        withLock {
            .init(ownership: control.snapshot(), maintenance: maintenance.phase,
                  reviewRequired: faulted, pendingOperation: pending?.id)
        }
    }

    @discardableResult
    public func observeConsole(uid: UInt32?, acquiredAt: TimeInterval, now: TimeInterval) throws -> OwnershipSnapshot {
        try withLock {
            try advanceTime(now)
            do {
                let d = try control.observeConsole(uid: uid, acquiredAt: acquiredAt, now: now)
                reconcileOwner()
                return d
            } catch {
                reconcileOwner()
                throw error
            }
        }
    }

    private func maintenanceObservation(_ observed: RuntimeServiceObservation) -> MaintenanceObservation {
        let state = control.snapshot()
        return .init(acquiredAt: observed.acquiredAt, registration: observed.registration,
                     installed: observed.installed, serviceStopped: observed.stopped,
                     ownership: state.status, hasCheckpoint: state.hasCheckpoint, macOSMajor: observed.macOSMajor)
    }

    @discardableResult
    public func observeService(_ observation: RuntimeServiceObservation, now: TimeInterval) throws -> MaintenanceDecision? {
        try withLock {
            try advanceTime(now)
            guard observation.acquiredAt.isFinite, observation.acquiredAt >= 0,
                  observation.acquiredAt <= now, now - observation.acquiredAt < Self.serviceValidity,
                  serviceWatermark.map({ observation.acquiredAt > $0 }) ?? true else {
                service = nil
                if owner != nil || maintenanceActive { revoke(now) }
                throw RuntimeError.invalidObservation
            }
            // After a verified maintenance transaction, the next service
            // observation must agree with its target. A fresh timestamp alone
            // cannot establish that an unexpected installation is legitimate.
            if maintenance.phase == .completed {
                let consistent: Bool
                if maintenance.kind == .remove {
                    consistent = observation.installed == nil && observation.registration == .notRegistered && observation.stopped
                } else {
                    consistent = observation.installed == maintenance.target &&
                        (observation.registration == .enabled || observation.registration == .requiresApproval)
                }
                guard consistent else {
                    service = nil
                    revoke(now)
                    throw RuntimeError.invalidObservation
                }
            }
            // A running owner cannot survive a manifest or registration change.
            if owner != nil && (!observation.ready || observation.installed != service?.installed) {
                revoke(now)
            }
            service = observation
            serviceWatermark = observation.acquiredAt
            guard maintenanceActive, !faulted else { return nil }
            let d = MaintenanceCoordinator.advance(.observe(maintenanceObservation(observation)),
                                                   memory: maintenance, now: now, simulationAllowed: simulationAllowed)
            maintenance = d.nextMemory
            if maintenance.phase == .reviewRequired { revoke(now) }
            // Completion proves only the scripted maintenance readback.
            // Require a later, fresh service observation before acquisition.
            if maintenance.phase == .completed { service = nil }
            return d
        }
    }

    public func acquire(peer: PeerIdentity, now: TimeInterval) throws -> OwnerSession {
        try withLock {
            try advanceTime(now)
            try requireAvailable()
            let session = try control.acquire(peer: peer, now: now)
            owner = session
            policy = .init()
            lastVerified = nil
            return session
        }
    }

    public func release(_ session: OwnerSession, now: TimeInterval) throws {
        try withLock {
            try validate(session, now: now)
            _ = try control.release(session, now: now)
            reconcileOwner()
        }
    }

    public func disconnected(_ session: OwnerSession, now: TimeInterval) throws {
        try withLock {
            try advanceTime(now)
            _ = try control.disconnected(session, now: now)
            reconcileOwner()
        }
    }

    public func serviceUnavailable(now: TimeInterval) throws {
        try withLock {
            try advanceTime(now)
            service = nil
            if owner != nil || maintenanceActive { revoke(now) }
        }
    }

    public func tick(now: TimeInterval) throws {
        try withLock { try advanceTime(now) }
    }

    public func requestMaintenance(_ kind: MaintenanceKind, target: InstallationManifest?,
                                   now: TimeInterval) throws -> MaintenanceDecision {
        try withLock {
            try advanceTime(now)
            guard simulationAllowed else { throw RuntimeError.simulationRequired }
            guard !faulted else { throw RuntimeError.reviewRequired }
            guard !maintenanceActive else { throw RuntimeError.maintenanceActive }
            guard let service else { throw RuntimeError.serviceUnavailable }
            let d = MaintenanceCoordinator.advance(.request(kind, target: target,
                observation: maintenanceObservation(service)), memory: maintenance,
                now: now, simulationAllowed: true)
            maintenance = d.nextMemory
            if maintenance.phase == .reviewRequired { revoke(now) }
            return d
        }
    }

    public func acknowledgeMaintenance(_ feedback: MaintenanceFeedback, now: TimeInterval) throws -> MaintenanceDecision {
        try withLock {
            try advanceTime(now)
            guard !faulted else { throw RuntimeError.reviewRequired }
            guard maintenanceActive else { throw RuntimeError.invalidFeedback }
            let d = MaintenanceCoordinator.advance(.acknowledge(feedback), memory: maintenance,
                                                   now: now, simulationAllowed: simulationAllowed)
            maintenance = d.nextMemory
            if maintenance.phase == .reviewRequired { revoke(now) }
            return d
        }
    }

    public func evaluate(_ event: SafetyEvent, sample: SleepSample? = nil,
                         session: OwnerSession, now: TimeInterval) throws -> RuntimePolicyResult {
        try withLock {
            try validate(session, now: now)
            // An outstanding command cannot be silently superseded by a new
            // policy event (including sleep or thermal escalation). Fail closed.
            // Production requires explicit cancellation/restore semantics.
            guard pending == nil else { revoke(now); throw RuntimeError.operationOutstanding }
            let d = SafetyCoordinator.advance(event, sample: sample, memory: policy,
                                               now: now, simulationAllowed: true)
            guard d.status != .fault else { revoke(now); throw RuntimeError.policyFault }
            if d.intent == .none {
                policy = d.nextMemory
                return .init(decision: d, prepared: nil)
            }
            guard let operation = JournalOperation(rawValue: d.intent.rawValue) else {
                revoke(now); throw RuntimeError.policyFault
            }
            do {
                let record = try control.begin(operation, session: session,
                                               inhibitCharging: d.inhibitCharging, now: now)
                pending = record
                recoveryAttempt = d.recoveryAttempt
                policy = d.nextMemory
                return .init(decision: d, prepared: record)
            } catch { revoke(now); throw error }
        }
    }

    // Explicit terminal handover, never an automatic policy proposal. Only
    // the internal concrete mock executor uses this entry point.
    internal func prepareSystemRestoration(session: OwnerSession, now: TimeInterval) throws -> JournalRecord {
        try withLock {
            try validate(session, now: now)
            guard pending == nil, let lastVerified,
                  lastVerified.operation == .allowCharging || lastVerified.operation == .inhibitCharging ||
                      lastVerified.operation == .restoreAdapter,
                  policy.sleep.phase == .awake, policy.recovery.status == .idle,
                  !policy.sleep.policyMemory.thermal.holding,
                  policy.sleep.lastSettings?.thermal.enabled == false else {
                throw RuntimeError.policyFault
            }
            do {
                let r = try control.begin(.restoreSystem, session: session, now: now)
                pending = r
                recoveryAttempt = nil
                return r
            } catch { revoke(now); throw error }
        }
    }

    public func acknowledge(_ feedback: JournalAcknowledgement, session: OwnerSession,
                            now: TimeInterval) throws -> JournalRecord {
        try withLock {
            try validate(session, now: now)
            guard let pending, pending.phase == .prepared,
                  pending.id == feedback.id, pending.operation == feedback.operation else {
                throw RuntimeError.invalidFeedback
            }
            do {
                let r = try control.acknowledge(feedback, session: session, now: now)
                self.pending = r
                guard r.phase == .acknowledged else { throw RuntimeError.operationFailed }
                if let attempt = recoveryAttempt {
                    let d = SafetyCoordinator.advance(.tick, memory: policy, now: now,
                        feedback: .init(attemptID: attempt.id, operation: attempt.operation, outcome: .confirmed),
                        simulationAllowed: true)
                    guard d.status == .awaitingObservation, d.intent == .none else { throw RuntimeError.policyFault }
                    policy = d.nextMemory
                }
                return r
            } catch { revoke(now); throw error }
        }
    }

    public func verify(_ readback: JournalReadback, sample: SleepSample? = nil,
                       session: OwnerSession, now: TimeInterval) throws -> JournalRecord {
        try withLock {
            try validate(session, now: now)
            guard let pending, pending.phase == .acknowledged,
                  pending.id == readback.id, pending.operation == readback.operation else {
                throw RuntimeError.invalidFeedback
            }
            do {
                var nextPolicy = policy
                if recoveryAttempt != nil {
                    // Recovery also requires the existing policy's independent
                    // fresh adapter observation; no journal-only completion.
                    guard let sample, sample.acquiredAt == readback.acquiredAt else {
                        throw RuntimeError.invalidFeedback
                    }
                    let d = SafetyCoordinator.advance(.sample, sample: sample, memory: policy,
                                                       now: now, simulationAllowed: true)
                    guard d.reason == .recoveryVerified, d.intent == .none else { throw RuntimeError.policyFault }
                    nextPolicy = d.nextMemory
                }
                let r = try control.verify(readback, session: session, now: now)
                self.pending = r
                guard r.phase == .verified else { throw RuntimeError.operationFailed }
                policy = nextPolicy
                lastVerified = r
                self.pending = nil
                recoveryAttempt = nil
                return r
            } catch { revoke(now); throw error }
        }
    }
}
#endif

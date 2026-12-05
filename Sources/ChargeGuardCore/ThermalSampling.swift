import Foundation

public enum ThermalSamplingMode: String, Encodable, Sendable {
    case registryDiagnostic, simulation
}
public enum ThermalSamplingState: String, Encodable, Sendable {
    case unavailable, awaitingSample, fresh, stale, sleeping, clockFault
}
public enum ThermalSamplingReason: String, Encodable, Sendable {
    case startup, requested, observed, invalidEvidence, outsideRequestWindow
    case requestTimeout, expired, sleep, wake, invalidClock, sourceInterrupted
}
public enum ThermalSamplingError: Error, Equatable, Sendable {
    case simulationRequired, wrongMode, invalidTicket, clockFault
}
public struct ThermalSamplingTicket: Equatable, Sendable {
    fileprivate let sessionID: UUID
    public let generation: Int
    public let sequence: Int
    public let startedAt: TimeInterval
}
public struct ThermalSamplingReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let mode: ThermalSamplingMode
    public let state: ThermalSamplingState
    public let reason: ThermalSamplingReason
    public let generation: Int
    public let evidence: ThermalEvidence?
    // Conservative start of observation window, NOT hardware sensor timestamp.
    public let windowStartedAt: TimeInterval?
    public let executionAuthorized = false
    public let physicalPolicyAvailable = false
}

// Event-driven, single serialized caller. One pending request, one evidence
// record, no unbounded history, no timers and no physical control.
public final class ThermalSamplingSession {
    public static let minimumInterval: TimeInterval = 10
    public static let requestTimeout: TimeInterval = 5
    public static let maximumAge: TimeInterval = 60
    public let mode: ThermalSamplingMode
    private let id = UUID()
    private var generation = 0
    private var sequence = 0
    private var lastNow: TimeInterval?
    private var lastRequestAt: TimeInterval?
    private var pending: ThermalSamplingTicket?
    private var evidence: ThermalEvidence?
    private var windowStartedAt: TimeInterval?
    private var state: ThermalSamplingState = .unavailable
    private var reason: ThermalSamplingReason = .startup

    public init(mode: ThermalSamplingMode = .registryDiagnostic,
                simulationAllowed: Bool = false) throws {
        guard mode != .simulation || simulationAllowed else { throw ThermalSamplingError.simulationRequired }
        self.mode = mode
    }

    private func invalidate(_ state: ThermalSamplingState, _ reason: ThermalSamplingReason) {
        pending = nil
        evidence = nil
        windowStartedAt = nil
        self.state = state
        self.reason = reason
    }
    private func advanceClock(_ now: TimeInterval) throws {
        guard state != .clockFault else { throw ThermalSamplingError.clockFault }
        guard now.isFinite, now >= 0, lastNow.map({ now >= $0 }) ?? true else {
            invalidate(.clockFault, .invalidClock)
            throw ThermalSamplingError.clockFault
        }
        lastNow = now
        if let pending, now - pending.startedAt >= Self.requestTimeout {
            invalidate(.unavailable, .requestTimeout)
        } else if state == .fresh, let start = windowStartedAt, now - start >= Self.maximumAge {
            invalidate(.stale, .expired)
        }
    }
    private func report() -> ThermalSamplingReport {
        .init(mode: mode, state: state, reason: reason, generation: generation,
              evidence: evidence, windowStartedAt: windowStartedAt)
    }

    public func tick(now: TimeInterval) throws -> ThermalSamplingReport {
        try advanceClock(now)
        return report()
    }

    public func begin(now: TimeInterval) throws -> ThermalSamplingTicket? {
        try advanceClock(now)
        guard state != .sleeping, pending == nil,
              lastRequestAt.map({ now - $0 >= Self.minimumInterval }) ?? true else { return nil }
        guard sequence < Int.max else {
            invalidate(.clockFault, .invalidClock)
            throw ThermalSamplingError.clockFault
        }
        sequence += 1
        lastRequestAt = now
        // Never carry a previous cool sample through a new failed request.
        invalidate(.awaitingSample, .requested)
        let ticket = ThermalSamplingTicket(sessionID: id, generation: generation,
                                           sequence: sequence, startedAt: now)
        pending = ticket
        return ticket
    }

    private func requireTicket(_ ticket: ThermalSamplingTicket, now: TimeInterval) throws {
        try advanceClock(now)
        guard pending == ticket, ticket.sessionID == id, ticket.generation == generation else {
            throw ThermalSamplingError.invalidTicket
        }
    }
    private func finish(_ ticket: ThermalSamplingTicket, evidence value: ThermalEvidence) -> ThermalSamplingReport {
        pending = nil
        evidence = value
        if value.status == .diagnosticOnly || value.status == .simulationOnly {
            state = .fresh
            reason = .observed
            windowStartedAt = ticket.startedAt
        } else {
            state = .unavailable
            reason = .invalidEvidence
            windowStartedAt = nil
        }
        return report()
    }
    public func completeRegistry(_ ticket: ThermalSamplingTicket, snapshot: BatterySnapshot,
                                 now: TimeInterval) throws -> ThermalSamplingReport {
        guard mode == .registryDiagnostic else { throw ThermalSamplingError.wrongMode }
        try requireTicket(ticket, now: now)
        return finish(ticket, evidence: ThermalEvidenceEvaluator.registry(snapshot: snapshot))
    }
    public func completeSimulation(_ ticket: ThermalSamplingTicket, sample: ThermalSample?,
                                   now: TimeInterval) throws -> ThermalSamplingReport {
        guard mode == .simulation else { throw ThermalSamplingError.wrongMode }
        try requireTicket(ticket, now: now)
        if let sample, sample.acquiredAt.isFinite, sample.acquiredAt < ticket.startedAt {
            invalidate(.unavailable, .outsideRequestWindow)
            return report()
        }
        return finish(ticket, evidence: ThermalEvidenceEvaluator.simulation(sample, now: now))
    }

    // Always consume via this session so expiry and epoch invalidation apply.
    public func simulationSample(now: TimeInterval) throws -> ThermalSample? {
        try advanceClock(now)
        guard mode == .simulation, state == .fresh else { return nil }
        return evidence?.simulationSample(now: now, simulationAllowed: true)
    }

    // A caller-observed interruption (including an unqualified indication
    // of changed temperature) invalidates evidence, not a new measurement.
    // Preserve rate limiting and the sleep state; cancel any pending ticket.
    public func invalidateObservation(now: TimeInterval) throws -> ThermalSamplingReport {
        try advanceClock(now)
        if state != .sleeping { invalidate(.unavailable, .sourceInterrupted) }
        return report()
    }

    private func newEpoch(_ state: ThermalSamplingState, _ reason: ThermalSamplingReason) throws {
        guard generation < Int.max else {
            invalidate(.clockFault, .invalidClock)
            throw ThermalSamplingError.clockFault
        }
        generation += 1
        lastRequestAt = nil
        invalidate(state, reason)
    }
    public func sleep(now: TimeInterval) throws -> ThermalSamplingReport {
        try advanceClock(now)
        if state != .sleeping { try newEpoch(.sleeping, .sleep) }
        return report()
    }
    public func wake(now: TimeInterval) throws -> ThermalSamplingReport {
        try advanceClock(now)
        // Even a wake without a matching sleep invalidates previous evidence.
        try newEpoch(.unavailable, .wake)
        return report()
    }
}

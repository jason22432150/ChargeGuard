import Foundation

public enum MonitorThermalError: Error, Equatable, Sendable {
    case invalidEnvelope, invalidTransition, faultLatched
}
public struct MonitorThermalReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let battery: MonitorUpdate
    public let thermal: ThermalSamplingReport
    public let executionAuthorized = false
    public let physicalPolicyAvailable = false
}

// Consumes one serial BatteryMonitor stream, synchronously at emission.
// No separate reader, timers, OS callbacks, mock intent or control. Create
// a fresh coordinator for each monitor start. Old reports are not live data.
public final class MonitorThermalCoordinator {
    private let sampler: ThermalSamplingSession
    private var sessionID: UUID?
    private var sequence = 0
    private var generation = 0
    private var lastEmittedAt: TimeInterval?
    private var sleeping = false
    private var fault = false

    public init() throws { sampler = try ThermalSamplingSession() }

    public func consume(_ update: MonitorUpdate) throws -> MonitorThermalReport {
        guard !fault else { throw MonitorThermalError.faultLatched }
        do {
            guard let stamp = update.stamp, stamp.emittedAt.isFinite, stamp.emittedAt >= 0,
                  lastEmittedAt.map({ stamp.emittedAt >= $0 }) ?? true,
                  sequence < Int.max, stamp.sequence == sequence + 1,
                  sessionID.map({ $0 == stamp.sessionID }) ?? (update.reason == .startup),
                  (update.freshness == .fresh) == (update.snapshot != nil) else {
                throw MonitorThermalError.invalidEnvelope
            }
            let boundary = update.reason == .sleep || update.reason == .wake
            guard generation < Int.max,
                  stamp.generation == generation + (boundary ? 1 : 0),
                  (update.reason == .startup) == (sequence == 0) else {
                throw MonitorThermalError.invalidTransition
            }
            let thermal: ThermalSamplingReport
            if update.reason == .sleep {
                guard !sleeping, stamp.acquiredAt == nil, update.snapshot == nil else {
                    throw MonitorThermalError.invalidTransition
                }
                thermal = try sampler.sleep(now: stamp.emittedAt)
                sleeping = true
            } else {
                guard let start = stamp.acquiredAt, start.isFinite, start >= 0,
                      start <= stamp.emittedAt,
                      lastEmittedAt.map({ start >= $0 }) ?? true,
                      !sleeping || update.reason == .wake else {
                    throw MonitorThermalError.invalidEnvelope
                }
                if update.reason == .wake {
                    _ = try sampler.wake(now: start)
                    sleeping = false
                }
                if let snapshot = update.snapshot {
                    if let ticket = try sampler.begin(now: start) {
                        let current = try sampler.tick(now: stamp.emittedAt)
                        thermal = current.reason == .requestTimeout ? current :
                            try sampler.completeRegistry(ticket, snapshot: snapshot, now: stamp.emittedAt)
                    } else {
                        // Invalid observations must not leave an old value
                        // visible merely because the thermal request is not due.
                        let candidate = ThermalEvidenceEvaluator.registry(snapshot: snapshot)
                        if candidate.status != .diagnosticOnly {
                            thermal = try sampler.invalidateObservation(now: stamp.emittedAt)
                        } else {
                            thermal = try sampler.tick(now: stamp.emittedAt)
                        }
                    }
                } else {
                    thermal = try sampler.invalidateObservation(now: stamp.emittedAt)
                }
            }
            sessionID = stamp.sessionID
            generation = stamp.generation
            sequence = stamp.sequence
            lastEmittedAt = stamp.emittedAt
            return .init(battery: update, thermal: thermal)
        } catch {
            // Sticky fault for this stream; no later report can reuse cached
            // evidence. A new monitor start must create a new coordinator.
            fault = true
            throw error
        }
    }
}

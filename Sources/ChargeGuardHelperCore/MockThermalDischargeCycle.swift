#if os(macOS)
import Foundation
import ChargeGuardCore
import ChargeGuardHardware

public enum ThermalDischargePhase: String, Encodable, Sendable {
    case ready, sampling, awaitingReadback, discharging, restored, noDischarge, reviewRequired
}
public struct ThermalDischargeStatus: Encodable, Sendable {
    public let phase: ThermalDischargePhase
    public let sampling: ThermalSamplingReport?
    public let cycle: DischargeCycleStatus
    public let simulated = true
    public let executionAuthorized = false
}

// Explicitly sampled, bounded, serialized fixture. The concrete cycle owns
// Runtime, backend, UUID correlation and persistence. No external ACK/readback.
public final class MockThermalDischargeCycle {
    private let sampler: ThermalSamplingSession
    private let cycle: MockDischargeCycle
    private var phase: ThermalDischargePhase = .ready
    private var ticket: ThermalSamplingTicket?
    private var sampling: ThermalSamplingReport?
    private var continuing = false

    public init(directoryURL: URL, snapshot: BatterySnapshot, settings: PolicySettings,
                now: TimeInterval, simulationAllowed: Bool = false,
                fault: MockHardwareFault = .none) throws {
        guard simulationAllowed else { throw DischargeCycleError.simulationRequired }
        guard settings.enabled, settings.thermal.enabled, settings.aboveLimitMode == .discharge,
              settings.sleepChargingMode == .maintain else { throw DischargeCycleError.unsupportedPolicy }
        sampler = try ThermalSamplingSession(mode: .simulation, simulationAllowed: true)
        cycle = try MockDischargeCycle(directoryURL: directoryURL, snapshot: snapshot, settings: settings,
                                      now: now, simulationAllowed: true, fault: fault)
    }

    public func status() -> ThermalDischargeStatus {
        .init(phase: phase, sampling: sampling, cycle: cycle.status())
    }
    private func fail(_ now: TimeInterval) {
        phase = .reviewRequired
        ticket = nil
        cycle.lockForReview(now)
    }
    // A rate-limited call returns false and leaves the prior phase unchanged.
    // No new policy evaluation or SOC mutation occurs.
    @discardableResult
    public func beginSampling(now: TimeInterval) throws -> Bool {
        guard phase == .ready || phase == .discharging else { throw DischargeCycleError.invalidTransition }
        do {
            guard let t = try sampler.begin(now: now) else { return false }
            continuing = phase == .discharging
            ticket = t
            sampling = try sampler.tick(now: now)
            phase = .sampling
            return true
        } catch { fail(now); throw error }
    }

    @discardableResult
    public func evaluate(sample: ThermalSample?, chargePercent: Double? = nil,
                         now: TimeInterval) throws -> ThermalDischargeStatus {
        guard phase == .sampling, let ticket,
              continuing == (chargePercent != nil) else { throw DischargeCycleError.invalidTransition }
        do {
            let current = try sampler.tick(now: now)
            if current.reason == .requestTimeout {
                sampling = current
            } else {
                sampling = try sampler.completeSimulation(ticket, sample: sample, now: now)
            }
            self.ticket = nil
            let accepted = try sampler.simulationSample(now: now)
            let result: DischargeCycleStatus
            if let chargePercent {
                result = try cycle.advanceSampled(chargePercent: chargePercent, temperature: accepted, now: now)
            } else {
                result = try cycle.startSampled(temperature: accepted, now: now)
            }
            switch result.phase {
            case .awaitingReadback: phase = .awaitingReadback
            case .noDischarge: phase = .noDischarge
            default: throw DischargeCycleError.unexpectedIntent
            }
            return status()
        } catch { fail(now); throw error }
    }

    // Model a loss/change indication arriving during an outstanding command.
    // It is conservative invalidation, not a new qualified hot measurement.
    // The next verification must use unavailable temperature, not an old cool
    // sample. No cancellation, automatic replacement or retry is attempted.
    public func interruptTemperatureEvidence(now: TimeInterval) throws -> ThermalDischargeStatus {
        guard phase == .awaitingReadback else { throw DischargeCycleError.invalidTransition }
        do {
            sampling = try sampler.invalidateObservation(now: now)
            return status()
        } catch { fail(now); throw error }
    }

    @discardableResult
    public func verify(now: TimeInterval) throws -> ThermalDischargeStatus {
        guard phase == .awaitingReadback else { throw DischargeCycleError.invalidTransition }
        do {
            sampling = try sampler.tick(now: now)
            let accepted = try sampler.simulationSample(now: now)
            let result = try cycle.verifySampled(temperature: accepted, now: now)
            switch result.phase {
            case .discharging: phase = .discharging
            case .restored: phase = .restored
            case .noDischarge: phase = .noDischarge
            default: throw DischargeCycleError.unexpectedIntent
            }
            return status()
        } catch { fail(now); throw error }
    }
}
#endif

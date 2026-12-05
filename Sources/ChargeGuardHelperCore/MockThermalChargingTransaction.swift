#if os(macOS)
import Foundation
import ChargeGuardCore
import ChargeGuardHardware

public enum ThermalChargingPhase: String, Encodable, Sendable {
    case ready, sampling, awaitingReadback, verified, noOperation, reviewRequired
}
public struct ThermalChargingStatus: Encodable, Sendable {
    public let phase: ThermalChargingPhase
    // Last sampling report at evaluation, not a live sensor or authorization.
    public let sampling: ThermalSamplingReport?
    public let transaction: ChargingTransactionStatus
    public let simulated = true
    public let executionAuthorized = false
}

// One-shot fixed-SOC simulation. Private ticket/session and transaction;
// callers provide only explicit fixture samples, never ACK/readback. No
// scheduler, physical sensor, live control, or cooling/release mechanism.
public final class MockThermalChargingTransaction {
    private let sampler: ThermalSamplingSession
    private let transaction: MockChargingTransaction
    private let settings: PolicySettings
    private var ticket: ThermalSamplingTicket?
    private var sampling: ThermalSamplingReport?
    private var phase: ThermalChargingPhase = .ready

    public init(directoryURL: URL, snapshot: BatterySnapshot, settings: PolicySettings,
                now: TimeInterval, simulationAllowed: Bool = false,
                fault: MockHardwareFault = .none) throws {
        guard simulationAllowed else { throw ChargingTransactionError.simulationRequired }
        guard settings.enabled, settings.thermal.enabled, settings.aboveLimitMode == .maintain,
              settings.sleepChargingMode == .maintain else { throw ChargingTransactionError.unsupportedPolicy }
        self.settings = settings
        sampler = try ThermalSamplingSession(mode: .simulation, simulationAllowed: true)
        transaction = try MockChargingTransaction(directoryURL: directoryURL, snapshot: snapshot, now: now,
                          simulationAllowed: true, fault: fault, thermalFixture: true)
    }
    public func status() -> ThermalChargingStatus {
        .init(phase: phase, sampling: sampling, transaction: transaction.status())
    }
    private func fail(_ now: TimeInterval) {
        phase = .reviewRequired
        ticket = nil
        transaction.lockForReview(now: now)
    }

    @discardableResult
    public func beginSampling(now: TimeInterval) throws -> ThermalChargingStatus {
        guard phase == .ready else { throw ChargingTransactionError.invalidTransition }
        do {
            guard let t = try sampler.begin(now: now) else { throw ChargingTransactionError.invalidTransition }
            ticket = t
            sampling = try sampler.tick(now: now)
            phase = .sampling
            return status()
        } catch { fail(now); throw error }
    }

    @discardableResult
    public func evaluate(sample: ThermalSample?, now: TimeInterval) throws -> ThermalChargingStatus {
        guard phase == .sampling, let ticket else { throw ChargingTransactionError.invalidTransition }
        do {
            let current = try sampler.tick(now: now)
            if current.reason == .requestTimeout {
                // A late value cannot turn into a fresh observation. Evaluate
                // missing temperature while the existing owner remains valid.
                sampling = current
            } else {
                sampling = try sampler.completeSimulation(ticket, sample: sample, now: now)
            }
            self.ticket = nil
            let accepted = try sampler.simulationSample(now: now)
            let proposed = try transaction.startThermal(settings: settings, thermalSample: accepted, now: now)
            switch proposed.phase {
            case .awaitingReadback: phase = .awaitingReadback
            case .noOperation: phase = .noOperation
            default: throw ChargingTransactionError.unexpectedOperation
            }
            return status()
        } catch { fail(now); throw error }
    }

    @discardableResult
    public func verify(now: TimeInterval) throws -> ThermalChargingStatus {
        guard phase == .awaitingReadback else { throw ChargingTransactionError.invalidTransition }
        do {
            _ = try transaction.verify(now: now)
            phase = .verified
            return status()
        } catch { fail(now); throw error }
    }
}
#endif

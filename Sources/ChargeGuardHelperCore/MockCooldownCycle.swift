#if os(macOS)
import Foundation
import ChargeGuardCore
import ChargeGuardHardware

public enum CooldownPhase: String, Encodable, Sendable {
    case ready, sampling, awaitingReadback, holding, completed, reviewRequired
}
public enum CooldownError: Error, Equatable, Sendable {
    case invalidTransition, invalidFixture, capacityExceeded, unexpectedIntent, evidenceInterrupted
}
public struct CooldownStatus: Encodable, Sendable {
    public let phase: CooldownPhase
    public let sampling: ThermalSamplingReport?
    public let transaction: ChargingTransactionStatus
    public let evaluations: Int
    public let simulated = true
    public let executionAuthorized = false
}

// Bounded serialized fixture, not a production executor. Same runtime,
// owner, policy memory and backend throughout. No timers or native control.
public final class MockCooldownCycle {
    public static let maximumEvaluations = 128
    private let sampler: ThermalSamplingSession
    private let transaction: MockChargingTransaction
    private let settings: PolicySettings
    private var phase: CooldownPhase = .ready
    private var ticket: ThermalSamplingTicket?
    private var sampling: ThermalSamplingReport?
    private var evaluations = 0

    public init(directoryURL: URL, snapshot: BatterySnapshot, settings: PolicySettings,
                now: TimeInterval, simulationAllowed: Bool = false,
                fault: MockHardwareFault = .none, resumeFault: MockHardwareFault = .none) throws {
        guard simulationAllowed else { throw ChargingTransactionError.simulationRequired }
        guard settings.enabled, settings.thermal.enabled, settings.aboveLimitMode == .maintain,
              settings.sleepChargingMode == .maintain else { throw ChargingTransactionError.unsupportedPolicy }
        guard snapshot.source == .mock, snapshot.presence == .present,
              snapshot.adapterConnection == .connected, snapshot.powerSource == .adapter,
              let soc = snapshot.chargePercent, soc.isFinite, (0...100).contains(soc),
              snapshot.isCharging != nil else { throw CooldownError.invalidFixture }
        self.settings = settings
        sampler = try ThermalSamplingSession(mode: .simulation, simulationAllowed: true)
        transaction = try MockChargingTransaction(directoryURL: directoryURL, snapshot: snapshot, now: now,
            simulationAllowed: true, fault: fault, thermalFixture: true, continuousThermal: true,
            resumeFault: resumeFault)
    }
    public func status() -> CooldownStatus {
        .init(phase: phase, sampling: sampling, transaction: transaction.status(), evaluations: evaluations)
    }
    private func fail(_ now: TimeInterval) {
        phase = .reviewRequired
        ticket = nil
        transaction.lockForReview(now: now)
    }
    public func refreshFixtureEvidence(now: TimeInterval) throws {
        guard phase == .ready || phase == .holding else { throw CooldownError.invalidTransition }
        do {
            sampling = try sampler.tick(now: now)
            try transaction.refreshCoolingFixture(now: now)
        } catch { fail(now); throw error }
    }
    @discardableResult
    public func beginSampling(now: TimeInterval) throws -> Bool {
        guard phase == .ready || phase == .holding else { throw CooldownError.invalidTransition }
        do {
            guard evaluations < Self.maximumEvaluations else { throw CooldownError.capacityExceeded }
            guard let t = try sampler.begin(now: now) else { return false }
            ticket = t
            sampling = try sampler.tick(now: now)
            phase = .sampling
            return true
        } catch { fail(now); throw error }
    }
    @discardableResult
    public func evaluate(sample: ThermalSample?, now: TimeInterval) throws -> CooldownStatus {
        guard phase == .sampling, let ticket else { throw CooldownError.invalidTransition }
        do {
            let current = try sampler.tick(now: now)
            if current.reason == .requestTimeout {
                sampling = current
            } else {
                sampling = try sampler.completeSimulation(ticket, sample: sample, now: now)
            }
            self.ticket = nil
            let accepted = try sampler.simulationSample(now: now)
            evaluations += 1
            let result = try transaction.startThermal(settings: settings, thermalSample: accepted, now: now)
            guard result.phase == .awaitingReadback,
                  !result.thermalInhibitRequired || result.record?.operation == .inhibitCharging else {
                throw CooldownError.unexpectedIntent
            }
            phase = .awaitingReadback
            return status()
        } catch { fail(now); throw error }
    }
    // Outstanding command remains uncertain; never replace the checkpoint.
    public func interruptTemperatureEvidence(now: TimeInterval) throws {
        guard phase == .awaitingReadback else { throw CooldownError.invalidTransition }
        do {
            sampling = try sampler.invalidateObservation(now: now)
            fail(now)
        } catch { fail(now); throw error }
    }
    @discardableResult
    public func verify(now: TimeInterval) throws -> CooldownStatus {
        guard phase == .awaitingReadback else { throw CooldownError.invalidTransition }
        do {
            sampling = try sampler.tick(now: now)
            let proposed = transaction.status()
            if proposed.record?.operation == .allowCharging {
                guard let sample = try sampler.simulationSample(now: now),
                      sample.celsius < Double(settings.thermal.maximumCelsius) else {
                    throw CooldownError.evidenceInterrupted
                }
            }
            let result = try transaction.verify(now: now)
            guard result.phase == .verified else { throw CooldownError.unexpectedIntent }
            phase = result.thermalInhibitRequired ? .holding : .completed
            return status()
        } catch { fail(now); throw error }
    }
}
#endif

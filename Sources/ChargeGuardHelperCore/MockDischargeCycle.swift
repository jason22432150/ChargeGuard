#if os(macOS)
import Foundation
import ChargeGuardCore
import ChargeGuardHardware

public enum DischargeCyclePhase: String, Encodable, Sendable {
    case ready, awaitingReadback, discharging, restored, noDischarge, reviewRequired
    case awaitingSystemReadback, systemReleased
}
public enum DischargeCycleError: Error, Equatable, Sendable {
    case simulationRequired, unsupportedPolicy, invalidTransition
    case invalidAcknowledgement, uncertainAcknowledgement, readbackMismatch, unexpectedIntent
}
public struct DischargeCycleStatus: Encodable, Sendable {
    public let phase: DischargeCyclePhase
    public let record: JournalRecord?
    public let policyReason: PolicyReason?
    public let snapshot: BatterySnapshot?
    public let runtime: RuntimeSnapshot
    public let simulated = true
    public let executionAuthorized = false
}

// Bounded, serialized, local fixture. Owns the runtime and concrete mock.
// Only explicit scripted SOC/temperature inputs; never accepts external ACKs
// or readbacks. No scheduler, IPC exposure or real hardware executor.
public final class MockDischargeCycle {
    private let runtime: HelperRuntimeCoordinator
    private let backend: MockHardwareBackend
    private let owner: OwnerSession
    private let settings: PolicySettings
    private var phase: DischargeCyclePhase = .ready
    private var record: JournalRecord?
    private var request: HardwareRequest?
    private var acknowledgement: HardwareAcknowledgement?
    private var policyReason: PolicyReason?
    private var snapshot: BatterySnapshot?
    private var temperature: ThermalSample?
    private var handover: MockSystemHandover?

    public init(directoryURL: URL, snapshot: BatterySnapshot, settings: PolicySettings,
                now: TimeInterval, simulationAllowed: Bool = false,
                fault: MockHardwareFault = .none, handoverFault: MockHardwareFault = .none) throws {
        guard simulationAllowed else { throw DischargeCycleError.simulationRequired }
        guard settings.aboveLimitMode == .discharge, settings.sleepChargingMode == .maintain else {
            throw DischargeCycleError.unsupportedPolicy
        }
        guard now.isFinite, now >= 0 else { throw HardwareError.invalidClock }
        backend = try MockHardwareBackend(snapshot: snapshot, simulationAllowed: true,
                                          fault: fault, evolvingDischarge: true, handoverFault: handoverFault)
        self.settings = settings
        let rt = try HelperRuntimeCoordinator(directoryURL: directoryURL, simulationAllowed: true)
        try rt.observeConsole(uid: 501, acquiredAt: now, now: now)
        try rt.observeService(.init(acquiredAt: now, registration: .enabled,
            installed: .init(build: 1), stopped: false, macOSMajor: 15), now: now)
        owner = try rt.acquire(peer: .init(pid: 123, effectiveUID: 501), now: now)
        runtime = rt
    }
    public func status() -> DischargeCycleStatus {
        .init(phase: phase, record: record, policyReason: policyReason,
              snapshot: snapshot, runtime: runtime.snapshot())
    }
    internal func lockForReview(_ now: TimeInterval) {
        phase = .reviewRequired
        try? runtime.serviceUnavailable(now: now)
    }
    private func sample(_ observed: HardwareReadback) -> SleepSample {
        .init(input: .init(settings: settings, freshness: .fresh, snapshot: observed.snapshot,
                          thermalSample: temperature), generation: 0, acquiredAt: observed.acquiredAt)
    }
    private func dispatch(_ observed: HardwareReadback, now: TimeInterval,
                          continuing: Bool) throws -> DischargeCycleStatus {
        snapshot = observed.snapshot
        let proposal = try runtime.evaluate(.sample, sample: sample(observed), session: owner, now: now)
        policyReason = proposal.decision.trace.policyReason
        guard let prepared = proposal.prepared else {
            guard !continuing else { throw DischargeCycleError.unexpectedIntent }
            phase = .noDischarge
            return status()
        }
        record = prepared
        guard !continuing || prepared.operation == .forceDischarge || prepared.operation == .restoreAdapter else {
            throw DischargeCycleError.unexpectedIntent
        }
        guard let command = HardwareCommand(rawValue: prepared.operation.rawValue) else {
            throw DischargeCycleError.unexpectedIntent
        }
        let req = HardwareRequest(id: prepared.id, command: command, inhibitCharging: prepared.inhibitCharging)
        request = req
        let ack = try backend.execute(req, now: now)
        acknowledgement = ack
        guard ack.requestID == req.id, ack.command == req.command, ack.inhibitCharging == req.inhibitCharging,
              ack.backendID == observed.backendID, ack.acknowledgedAt == now else {
            throw DischargeCycleError.invalidAcknowledgement
        }
        guard ack.status != .uncertain else { throw DischargeCycleError.uncertainAcknowledgement }
        record = try runtime.acknowledge(.init(id: prepared.id, operation: prepared.operation,
            succeeded: ack.status == .acknowledged), session: owner, now: now)
        phase = .awaitingReadback
        return status()
    }
    @discardableResult
    public func start(temperatureCelsius: Double? = nil, now: TimeInterval) throws -> DischargeCycleStatus {
        try startSampled(temperature: temperatureCelsius.map { .init(celsius: $0, acquiredAt: now) }, now: now)
    }
    internal func startSampled(temperature: ThermalSample?, now: TimeInterval) throws -> DischargeCycleStatus {
        guard phase == .ready else { throw DischargeCycleError.invalidTransition }
        do {
            try runtime.tick(now: now)
            guard !runtime.snapshot().reviewRequired else { throw RuntimeError.reviewRequired }
            self.temperature = temperature
            return try dispatch(backend.readback(now: now), now: now, continuing: false)
        } catch { lockForReview(now); throw error }
    }
    @discardableResult
    public func advance(chargePercent: Double, temperatureCelsius: Double? = nil,
                        now: TimeInterval) throws -> DischargeCycleStatus {
        try advanceSampled(chargePercent: chargePercent, temperature: temperatureCelsius.map { .init(celsius: $0, acquiredAt: now) }, now: now)
    }
    internal func advanceSampled(chargePercent: Double, temperature: ThermalSample?, now: TimeInterval) throws -> DischargeCycleStatus {
        guard phase == .discharging else { throw DischargeCycleError.invalidTransition }
        do {
            try runtime.tick(now: now)
            guard !runtime.snapshot().reviewRequired else { throw RuntimeError.reviewRequired }
            try backend.advanceDischargeFixture(chargePercent: chargePercent, now: now)
            self.temperature = temperature
            return try dispatch(backend.readback(now: now), now: now, continuing: true)
        } catch { lockForReview(now); throw error }
    }
    internal func verifySampled(temperature: ThermalSample?, now: TimeInterval) throws -> DischargeCycleStatus {
        guard phase == .awaitingReadback, let record else { throw DischargeCycleError.invalidTransition }
        self.temperature = temperature
        // An outstanding force/allow command is not proof of safety if its
        // temperature evidence has become unavailable or hot. No replacement
        // command may overwrite the uncertain journal checkpoint.
        if record.operation == .forceDischarge || record.operation == .allowCharging {
            guard let temperature, temperature.celsius.isFinite,
                  temperature.celsius < Double(settings.thermal.maximumCelsius),
                  temperature.acquiredAt <= now, now - temperature.acquiredAt <= ThermalPolicy.maxSampleAge else {
                lockForReview(now)
                throw DischargeCycleError.readbackMismatch
            }
        }
        // Restore passes the current evidence to SafetyCoordinator, which
        // rejects a newly stricter constraint on an unconstrained attempt.
        return try verify(now: now)
    }
    @discardableResult
    public func verify(now: TimeInterval) throws -> DischargeCycleStatus {
        guard phase == .awaitingReadback, let record, let request, let acknowledgement else {
            throw DischargeCycleError.invalidTransition
        }
        do {
            try runtime.tick(now: now)
            guard !runtime.snapshot().reviewRequired else { throw RuntimeError.reviewRequired }
            let read = try backend.readback(now: now)
            guard HardwareReadbackVerifier.confirms(request, acknowledgement: acknowledgement,
                                                   readback: read, now: now),
                  read.chargingPermission == .allowed || read.chargingPermission == .inhibited,
                  read.snapshot.powerSource == (record.operation == .forceDischarge ? .battery : .adapter),
                  read.chargingPermission != .inhibited || read.snapshot.isCharging == false else {
                throw DischargeCycleError.readbackMismatch
            }
            self.record = try runtime.verify(.init(id: record.id, operation: record.operation,
                acquiredAt: read.acquiredAt, adapterConnected: read.snapshot.adapterConnection == .connected,
                chargingPermitted: read.chargingPermission == .allowed,
                forcedDischarge: read.supplyMode == .forcedBattery),
                sample: record.operation == .restoreAdapter ? sample(read) : nil,
                session: owner, now: now)
            snapshot = read.snapshot
            switch record.operation {
            case .forceDischarge: phase = .discharging
            case .restoreAdapter: phase = .restored
            case .allowCharging, .inhibitCharging: phase = .noDischarge
            case .restoreSystem: throw DischargeCycleError.unexpectedIntent
            }
            return status()
        } catch { lockForReview(now); throw error }
    }
    public func beginSystemHandover(now: TimeInterval) throws -> SystemHandoverStatus {
        guard (phase == .restored || phase == .noDischarge), record?.phase == .verified,
              !settings.thermal.enabled else { throw SystemHandoverError.unsafeState }
        do {
            let tx = try MockSystemHandover.begin(runtime: runtime, backend: backend, owner: owner, now: now)
            handover = tx
            let result = tx.status(runtime: runtime)
            record = result.record
            phase = .awaitingSystemReadback
            return result
        } catch { lockForReview(now); throw error }
    }

    public func verifySystemHandover(now: TimeInterval) throws -> SystemHandoverStatus {
        guard phase == .awaitingSystemReadback, let handover else { throw DischargeCycleError.invalidTransition }
        do {
            let result = try handover.verify(runtime: runtime, backend: backend, owner: owner, now: now)
            record = result.record
            phase = .systemReleased
            self.handover = nil
            return result
        } catch { lockForReview(now); throw error }
    }
}
#endif

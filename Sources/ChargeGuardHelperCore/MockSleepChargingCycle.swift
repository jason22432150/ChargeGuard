#if os(macOS)
import Foundation
import ChargeGuardCore
import ChargeGuardHardware

public enum SleepChargingCyclePhase: String, Encodable, Sendable {
    case ready, awakeEvaluated, awaitingReadback, prepared, asleep, awaitingWakeSample, completed, reviewRequired
}
public enum SleepChargingCycleError: Error, Equatable, Sendable {
    case invalidFixture, invalidTransition, unexpectedIntent, invalidAcknowledgement, readbackMismatch
}
public struct SleepChargingCycleStatus: Encodable, Sendable {
    public let phase: SleepChargingCyclePhase
    public let sleepPhase: SleepPhase
    public let generation: Int
    public let trace: DecisionTrace?
    public let record: JournalRecord?
    public let snapshot: BatterySnapshot?
    public let runtime: RuntimeSnapshot
    public let simulated = true
    public let executionAuthorized = false
}

// One scripted short sleep/wake cycle, serialized caller. Owns concrete
// mock backend and runtime, never takes external readbacks/ACKs or OS events.
public final class MockSleepChargingCycle {
    private let runtime: HelperRuntimeCoordinator
    private let backend: MockHardwareBackend
    private let owner: OwnerSession
    private let settings: PolicySettings
    private var phase: SleepChargingCyclePhase = .ready
    private var afterVerification: SleepChargingCyclePhase = .ready
    private var sleepPhase: SleepPhase = .awake
    private var generation = 0
    private var trace: DecisionTrace?
    private var record: JournalRecord?
    private var snapshot: BatterySnapshot?
    private var temperature: ThermalSample?
    private var request: HardwareRequest?
    private var ack: HardwareAcknowledgement?

    public init(directoryURL: URL, snapshot: BatterySnapshot, settings: PolicySettings,
                now: TimeInterval, simulationAllowed: Bool = false,
                fault: MockHardwareFault = .none) throws {
        guard simulationAllowed else { throw ChargingTransactionError.simulationRequired }
        guard now.isFinite, now >= 0, snapshot.source == .mock, snapshot.presence == .present,
              snapshot.adapterConnection == .connected, snapshot.powerSource == .adapter,
              let soc = snapshot.chargePercent, soc.isFinite, (0...100).contains(soc),
              snapshot.isCharging != nil else { throw SleepChargingCycleError.invalidFixture }
        self.settings = settings
        backend = try MockHardwareBackend(snapshot: snapshot, simulationAllowed: true, fault: fault,
                                          correlatedChargingTelemetry: true)
        let rt = try HelperRuntimeCoordinator(directoryURL: directoryURL, simulationAllowed: true)
        try rt.observeConsole(uid: 501, acquiredAt: now, now: now)
        try rt.observeService(.init(acquiredAt: now, registration: .enabled,
            installed: .init(build: 1), stopped: false, macOSMajor: 15), now: now)
        owner = try rt.acquire(peer: .init(pid: 123, effectiveUID: 501), now: now)
        runtime = rt
    }
    public func status() -> SleepChargingCycleStatus {
        .init(phase: phase, sleepPhase: sleepPhase, generation: generation,
              trace: trace, record: record, snapshot: snapshot, runtime: runtime.snapshot())
    }
    private func fail(_ now: TimeInterval) {
        phase = .reviewRequired
        snapshot = nil
        temperature = nil
        try? runtime.serviceUnavailable(now: now)
    }
    private func sample(_ read: HardwareReadback) -> SleepSample {
        .init(input: .init(settings: settings, freshness: .fresh, snapshot: read.snapshot,
            thermalSample: temperature), generation: generation, acquiredAt: read.acquiredAt)
    }
    private func evaluate(_ event: SafetyEvent, temperature: ThermalSample?, now: TimeInterval,
                          next: SleepChargingCyclePhase) throws -> SleepChargingCycleStatus {
        do {
            try runtime.tick(now: now)
            guard !runtime.snapshot().reviewRequired else { throw RuntimeError.reviewRequired }
            self.temperature = ThermalEvidenceEvaluator.simulation(temperature, now: now)
                .simulationSample(now: now, simulationAllowed: true)
            let read = try backend.readback(now: now)
            snapshot = read.snapshot
            let result = try runtime.evaluate(event, sample: sample(read), session: owner, now: now)
            trace = result.decision.trace
            sleepPhase = result.decision.nextMemory.sleep.phase
            generation = result.decision.nextMemory.sleep.generation
            guard let prepared = result.prepared else {
                phase = next
                return status()
            }
            record = prepared
            guard let command = HardwareCommand(rawValue: prepared.operation.rawValue),
                  prepared.operation != .restoreSystem,
                  event != .prepare || prepared.operation != .forceDischarge else {
                throw SleepChargingCycleError.unexpectedIntent
            }
            let req = HardwareRequest(id: prepared.id, command: command, inhibitCharging: prepared.inhibitCharging)
            request = req
            let response = try backend.execute(req, now: now)
            ack = response
            guard response.requestID == req.id, response.backendID == read.backendID,
                  response.command == command, response.inhibitCharging == req.inhibitCharging,
                  response.acknowledgedAt == now, response.status != .uncertain else {
                throw SleepChargingCycleError.invalidAcknowledgement
            }
            record = try runtime.acknowledge(.init(id: prepared.id, operation: prepared.operation,
                succeeded: response.status == .acknowledged), session: owner, now: now)
            afterVerification = next
            phase = .awaitingReadback
            return status()
        } catch { fail(now); throw error }
    }
    @discardableResult
    public func evaluateAwake(temperature: ThermalSample? = nil, now: TimeInterval) throws -> SleepChargingCycleStatus {
        guard phase == .ready else { throw SleepChargingCycleError.invalidTransition }
        return try evaluate(.sample, temperature: temperature, now: now, next: .awakeEvaluated)
    }
    @discardableResult
    public func prepare(temperature: ThermalSample? = nil, now: TimeInterval) throws -> SleepChargingCycleStatus {
        guard phase == .ready || phase == .awakeEvaluated else { throw SleepChargingCycleError.invalidTransition }
        return try evaluate(.prepare, temperature: temperature, now: now, next: .prepared)
    }
    @discardableResult
    public func verify(now: TimeInterval) throws -> SleepChargingCycleStatus {
        guard phase == .awaitingReadback, let record, let request, let ack else {
            throw SleepChargingCycleError.invalidTransition
        }
        do {
            try runtime.tick(now: now)
            guard !runtime.snapshot().reviewRequired else { throw RuntimeError.reviewRequired }
            let read = try backend.readback(now: now)
            guard HardwareReadbackVerifier.confirms(request, acknowledgement: ack, readback: read, now: now),
                  read.chargingPermission == .allowed || read.chargingPermission == .inhibited,
                  read.snapshot.powerSource == (record.operation == .forceDischarge ? .battery : .adapter),
                  read.snapshot.isCharging != nil,
                  read.chargingPermission != .inhibited || read.snapshot.isCharging == false else {
                throw SleepChargingCycleError.readbackMismatch
            }
            self.record = try runtime.verify(.init(id: record.id, operation: record.operation,
                acquiredAt: read.acquiredAt, adapterConnected: read.snapshot.adapterConnection == .connected,
                chargingPermitted: read.chargingPermission == .allowed,
                forcedDischarge: read.supplyMode == .forcedBattery),
                sample: record.operation == .restoreAdapter ? sample(read) : nil, session: owner, now: now)
            snapshot = read.snapshot
            phase = afterVerification
            return status()
        } catch { fail(now); throw error }
    }
    private func boundary(_ event: SafetyEvent, next: SleepChargingCyclePhase, now: TimeInterval) throws -> SleepChargingCycleStatus {
        do {
            // A pending operation at sleep boundary is revoked by Runtime.
            // No replacement command, recovery retry or hardware read.
            let result = try runtime.evaluate(event, session: owner, now: now)
            guard result.prepared == nil, result.decision.intent == .none else {
                throw SleepChargingCycleError.unexpectedIntent
            }
            trace = result.decision.trace
            sleepPhase = result.decision.nextMemory.sleep.phase
            generation = result.decision.nextMemory.sleep.generation
            snapshot = nil
            temperature = nil
            phase = next
            return status()
        } catch { fail(now); throw error }
    }
    @discardableResult
    public func didSleep(now: TimeInterval) throws -> SleepChargingCycleStatus {
        guard phase == .prepared || phase == .awaitingReadback else { throw SleepChargingCycleError.invalidTransition }
        return try boundary(.didSleep, next: .asleep, now: now)
    }
    @discardableResult
    public func didWake(now: TimeInterval) throws -> SleepChargingCycleStatus {
        guard phase == .asleep else { throw SleepChargingCycleError.invalidTransition }
        return try boundary(.didWake, next: .awaitingWakeSample, now: now)
    }
    @discardableResult
    public func evaluateAfterWake(temperature: ThermalSample? = nil, now: TimeInterval) throws -> SleepChargingCycleStatus {
        guard phase == .awaitingWakeSample else { throw SleepChargingCycleError.invalidTransition }
        return try evaluate(.sample, temperature: temperature, now: now, next: .completed)
    }
}
#endif

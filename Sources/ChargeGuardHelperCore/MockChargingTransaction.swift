#if os(macOS)
import Foundation
import ChargeGuardCore
import ChargeGuardHardware

public enum ChargingTransactionPhase: String, Encodable, Sendable {
    case ready, noOperation, awaitingReadback, verified, reviewRequired
    case awaitingSystemReadback, systemReleased
}
public enum ChargingTransactionError: Error, Equatable, Sendable {
    case simulationRequired, unsupportedPolicy, invalidTransition
    case unexpectedOperation, acknowledgementUncertain, rejected, readbackMismatch
}
public struct ChargingTransactionStatus: Encodable, Sendable {
    public let phase: ChargingTransactionPhase
    public let record: JournalRecord?
    public let runtime: RuntimeSnapshot
    public let policyReason: PolicyReason?
    public let thermalInhibitRequired: Bool
    public let coolingSince: TimeInterval?
    public let simulated = true
    public let executionAuthorized = false
}

// One-shot fixture, not a production executor. Owns both mutable participants;
// external callers cannot supply ACKs or readbacks or access the mock backend.
// All calls must be serialized by the caller.
public final class MockChargingTransaction {
    private let runtime: HelperRuntimeCoordinator
    private let backend: MockHardwareBackend
    private let owner: OwnerSession
    private let thermalFixture: Bool
    private let continuousThermal: Bool
    private var coolingSince: TimeInterval?
    private var policyReason: PolicyReason?
    private var thermalInhibitRequired = false
    private var phase: ChargingTransactionPhase = .ready
    private var record: JournalRecord?
    private var request: HardwareRequest?
    private var acknowledgement: HardwareAcknowledgement?
    private var handover: MockSystemHandover?

    public convenience init(directoryURL: URL, snapshot: BatterySnapshot, now: TimeInterval,
                simulationAllowed: Bool = false, fault: MockHardwareFault = .none, handoverFault: MockHardwareFault = .none) throws {
        try self.init(directoryURL: directoryURL, snapshot: snapshot, now: now,
                      simulationAllowed: simulationAllowed, fault: fault, handoverFault: handoverFault,
                      thermalFixture: false)
    }

    internal init(directoryURL: URL, snapshot: BatterySnapshot, now: TimeInterval,
                  simulationAllowed: Bool, fault: MockHardwareFault, handoverFault: MockHardwareFault = .none,
                  thermalFixture: Bool, continuousThermal: Bool = false,
                  resumeFault: MockHardwareFault = .none) throws {
        guard simulationAllowed else { throw ChargingTransactionError.simulationRequired }
        guard now.isFinite, now >= 0 else { throw HardwareError.invalidClock }
        self.thermalFixture = thermalFixture
        self.continuousThermal = continuousThermal
        backend = try MockHardwareBackend(snapshot: snapshot, simulationAllowed: true, fault: fault,
                                          handoverFault: handoverFault, correlatedChargingTelemetry: thermalFixture,
                                          allowChargingFault: resumeFault)
        let rt = try HelperRuntimeCoordinator(directoryURL: directoryURL, simulationAllowed: true)
        // Fixed fictional host identity and service state for this fixture.
        // Neither is authenticated or obtained from the real OS.
        try rt.observeConsole(uid: 501, acquiredAt: now, now: now)
        try rt.observeService(.init(acquiredAt: now, registration: .enabled,
                                    installed: .init(build: 1), stopped: false, macOSMajor: 15), now: now)
        owner = try rt.acquire(peer: .init(pid: 123, effectiveUID: 501), now: now)
        runtime = rt
    }
    public func status() -> ChargingTransactionStatus {
        .init(phase: phase, record: record, runtime: runtime.snapshot(), policyReason: policyReason,
              thermalInhibitRequired: thermalInhibitRequired, coolingSince: coolingSince)
    }
    internal func lockForReview(now: TimeInterval) {
        phase = .reviewRequired
        // Keep existing persisted evidence. Do not manufacture a rejected
        // acknowledgement for an operation whose outcome is unknown.
        try? runtime.serviceUnavailable(now: now)
    }

    @discardableResult
    public func start(settings: PolicySettings, now: TimeInterval) throws -> ChargingTransactionStatus {
        try startInternal(settings: settings, thermalSample: nil, now: now, thermalPath: false)
    }

    internal func startThermal(settings: PolicySettings, thermalSample: ThermalSample?,
                               now: TimeInterval) throws -> ChargingTransactionStatus {
        try startInternal(settings: settings, thermalSample: thermalSample, now: now, thermalPath: true)
    }

    // Explicit renewal of fictional observations, not a lease extension.
    internal func refreshCoolingFixture(now: TimeInterval) throws {
        guard continuousThermal, phase == .ready || phase == .verified else {
            throw ChargingTransactionError.invalidTransition
        }
        do {
            try runtime.tick(now: now)
            guard !runtime.snapshot().reviewRequired, runtime.snapshot().ownership.status == .owned else {
                throw RuntimeError.reviewRequired
            }
            try runtime.observeConsole(uid: 501, acquiredAt: now, now: now)
            try runtime.observeService(.init(acquiredAt: now, registration: .enabled,
                installed: .init(build: 1), stopped: false, macOSMajor: 15), now: now)
            guard !runtime.snapshot().reviewRequired, runtime.snapshot().ownership.status == .owned else {
                throw RuntimeError.reviewRequired
            }
        } catch { lockForReview(now: now); throw error }
    }

    private func startInternal(settings: PolicySettings, thermalSample: ThermalSample?, now: TimeInterval,
                               thermalPath: Bool) throws -> ChargingTransactionStatus {
        guard phase == .ready || (continuousThermal && thermalPath && phase == .verified &&
              record?.operation == .inhibitCharging && thermalInhibitRequired) else {
            throw ChargingTransactionError.invalidTransition
        }
        guard thermalPath == thermalFixture, settings.aboveLimitMode == .maintain,
              settings.thermal.enabled == thermalPath,
              (!thermalPath || settings.enabled),
              settings.sleepChargingMode == .maintain else {
            throw ChargingTransactionError.unsupportedPolicy
        }
        do {
            let observed = try backend.readback(now: now)
            let sample = SleepSample(input: .init(settings: settings, freshness: .fresh,
                snapshot: observed.snapshot, thermalSample: thermalSample), generation: 0, acquiredAt: observed.acquiredAt)
            let proposed = try runtime.evaluate(.sample, sample: sample, session: owner, now: now)
            policyReason = proposed.decision.trace.policyReason
            thermalInhibitRequired = proposed.decision.inhibitCharging
            coolingSince = proposed.decision.nextMemory.sleep.policyMemory.thermal.coolingSince
            guard let prepared = proposed.prepared else {
                phase = .noOperation
                return status()
            }
            record = prepared
            let command: HardwareCommand
            switch prepared.operation {
            case .allowCharging:
                guard !thermalInhibitRequired else { throw ChargingTransactionError.unexpectedOperation }
                command = .allowCharging
            case .inhibitCharging: command = .inhibitCharging
            default: throw ChargingTransactionError.unexpectedOperation
            }
            // Runtime has already persisted the prepared checkpoint before
            // this concrete mock command is constructed and dispatched.
            let req = HardwareRequest(id: prepared.id, command: command,
                                      inhibitCharging: prepared.inhibitCharging)
            request = req
            let ack = try backend.execute(req, now: now)
            acknowledgement = ack
            guard ack.requestID == req.id, ack.command == req.command,
                  ack.inhibitCharging == req.inhibitCharging,
                  ack.backendID == observed.backendID, ack.acknowledgedAt == now else {
                throw ChargingTransactionError.acknowledgementUncertain
            }
            switch ack.status {
            case .uncertain:
                throw ChargingTransactionError.acknowledgementUncertain
            case .rejected:
                // Existing Runtime persists explicit negative ACK as failed,
                // then throws. Preserve that checkpoint on disk.
                _ = try runtime.acknowledge(.init(id: prepared.id, operation: prepared.operation,
                    succeeded: false), session: owner, now: now)
                throw ChargingTransactionError.rejected
            case .acknowledged:
                record = try runtime.acknowledge(.init(id: prepared.id, operation: prepared.operation,
                    succeeded: true), session: owner, now: now)
                phase = .awaitingReadback
                return status()
            }
        } catch {
            lockForReview(now: now)
            throw error
        }
    }

    @discardableResult
    public func verify(now: TimeInterval) throws -> ChargingTransactionStatus {
        guard phase == .awaitingReadback, let record, let request, let acknowledgement else {
            throw ChargingTransactionError.invalidTransition
        }
        do {
            try runtime.tick(now: now)
            guard !runtime.snapshot().reviewRequired else { throw RuntimeError.reviewRequired }
            let read = try backend.readback(now: now)
            guard HardwareReadbackVerifier.confirms(request, acknowledgement: acknowledgement,
                                                   readback: read, now: now),
                  read.supplyMode == .systemManaged,
                  read.chargingPermission == .allowed || read.chargingPermission == .inhibited else {
                throw ChargingTransactionError.readbackMismatch
            }
            if thermalFixture {
                guard read.snapshot.powerSource == .adapter, read.snapshot.isCharging != nil,
                      record.operation != .inhibitCharging || read.snapshot.isCharging == false else {
                    throw ChargingTransactionError.readbackMismatch
                }
            }
            // Map only verified fixture control flags. Do not infer charge
            // permission from the original static isCharging telemetry.
            self.record = try runtime.verify(.init(id: record.id, operation: record.operation,
                acquiredAt: read.acquiredAt, adapterConnected: read.snapshot.adapterConnection == .connected,
                chargingPermitted: read.chargingPermission == .allowed,
                forcedDischarge: read.supplyMode == .forcedBattery), session: owner, now: now)
            phase = .verified
            return status()
        } catch {
            lockForReview(now: now)
            throw error
        }
    }
    public func beginSystemHandover(now: TimeInterval) throws -> SystemHandoverStatus {
        guard phase == .verified, !thermalFixture else { throw SystemHandoverError.unsafeState }
        do {
            let tx = try MockSystemHandover.begin(runtime: runtime, backend: backend, owner: owner, now: now)
            handover = tx
            let result = tx.status(runtime: runtime)
            record = result.record
            phase = .awaitingSystemReadback
            return result
        } catch { lockForReview(now: now); throw error }
    }

    public func verifySystemHandover(now: TimeInterval) throws -> SystemHandoverStatus {
        guard phase == .awaitingSystemReadback, let handover else { throw ChargingTransactionError.invalidTransition }
        do {
            let result = try handover.verify(runtime: runtime, backend: backend, owner: owner, now: now)
            record = result.record
            phase = .systemReleased
            self.handover = nil
            return result
        } catch { lockForReview(now: now); throw error }
    }
}
#endif

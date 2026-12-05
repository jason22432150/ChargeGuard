#if os(macOS)
import Foundation
import ChargeGuardCore
import ChargeGuardHardware

public enum SystemHandoverError: Error, Equatable, Sendable {
    case unsafeState, uncertainAcknowledgement, readbackMismatch
}
public enum SystemHandoverPhase: String, Encodable, Sendable {
    case awaitingReadback, released
}
public struct SystemHandoverStatus: Encodable, Sendable {
    public let phase: SystemHandoverPhase
    public let record: JournalRecord
    public let runtime: RuntimeSnapshot
    public let simulated = true
    public let executionAuthorized = false
}

// Internal one-shot transaction. The enclosing fixture owns its Runtime and
// backend; external callers never supply an ACK, readback or release token.
internal struct MockSystemHandover {
    private let record: JournalRecord
    private let request: HardwareRequest
    private let ack: HardwareAcknowledgement

    static func begin(runtime: HelperRuntimeCoordinator, backend: MockHardwareBackend,
                      owner: OwnerSession, now: TimeInterval) throws -> Self {
        try runtime.tick(now: now)
        guard !runtime.snapshot().reviewRequired else { throw RuntimeError.reviewRequired }
        let prior = try backend.readback(now: now)
        guard prior.kind == .mock, prior.snapshot.source == .mock,
              prior.snapshot.presence == .present, prior.snapshot.chargePercent != nil,
              prior.snapshot.adapterConnection == .connected, prior.snapshot.powerSource == .adapter,
              prior.supplyMode == .systemManaged,
              prior.chargingPermission == .allowed || prior.chargingPermission == .inhibited else {
            throw SystemHandoverError.unsafeState
        }
        let prepared = try runtime.prepareSystemRestoration(session: owner, now: now)
        let req = HardwareRequest(id: prepared.id, command: .restoreSystem)
        let ack = try backend.execute(req, now: now)
        guard ack.requestID == req.id, ack.command == req.command, !ack.inhibitCharging,
              ack.backendID == prior.backendID, ack.acknowledgedAt == now,
              ack.status != .uncertain else { throw SystemHandoverError.uncertainAcknowledgement }
        let record = try runtime.acknowledge(.init(id: prepared.id, operation: .restoreSystem,
            succeeded: ack.status == .acknowledged), session: owner, now: now)
        return .init(record: record, request: req, ack: ack)
    }

    func status(runtime: HelperRuntimeCoordinator) -> SystemHandoverStatus {
        .init(phase: .awaitingReadback, record: record, runtime: runtime.snapshot())
    }

    func verify(runtime: HelperRuntimeCoordinator, backend: MockHardwareBackend,
                owner: OwnerSession, now: TimeInterval) throws -> SystemHandoverStatus {
        try runtime.tick(now: now)
        guard !runtime.snapshot().reviewRequired else { throw RuntimeError.reviewRequired }
        let read = try backend.readback(now: now)
        guard HardwareReadbackVerifier.confirms(request, acknowledgement: ack, readback: read, now: now),
              read.snapshot.powerSource == .adapter, read.snapshot.isCharging != nil,
              read.supplyMode == .systemManaged, read.chargingPermission == .systemManaged else {
            throw SystemHandoverError.readbackMismatch
        }
        let verified = try runtime.verify(.init(id: record.id, operation: .restoreSystem,
            acquiredAt: read.acquiredAt, adapterConnected: read.snapshot.adapterConnection == .connected,
            chargingPermitted: false, forcedDischarge: false, systemManaged: true),
            session: owner, now: now)
        // chargingPermitted=false above is not an assertion of inhibition:
        // restoreSystem verifies the explicit systemManaged flag instead.
        // Retain the existing conservative review-only release semantics.
        try runtime.release(owner, now: now)
        return .init(phase: .released, record: verified, runtime: runtime.snapshot())
    }
}
#endif

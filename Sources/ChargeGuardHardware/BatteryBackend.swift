import Foundation
import ChargeGuardCore
import ChargeGuardMonitoring

public enum HardwareBackendKind: String, Encodable, Sendable {
    case readOnly, mock
}
public enum HardwareCommand: String, Encodable, Sendable {
    case allowCharging, inhibitCharging, forceDischarge, restoreAdapter, restoreSystem
}
public enum HardwareError: Error, Equatable, Sendable {
    case controlUnavailable, simulationRequired, invalidClock, replayedRequest
    case capacityExceeded, invalidState, readbackUnavailable, reviewRequired
}
public struct HardwareRequest: Sendable {
    public let id: UUID
    public let command: HardwareCommand
    public let inhibitCharging: Bool
    public init(id: UUID = UUID(), command: HardwareCommand, inhibitCharging: Bool = false) {
        self.id = id
        self.command = command
        self.inhibitCharging = inhibitCharging
    }
}
public enum HardwareAcknowledgementStatus: String, Encodable, Sendable {
    case acknowledged, rejected, uncertain
}
public struct HardwareAcknowledgement: Encodable, Sendable {
    public let requestID: UUID
    public let backendID: UUID
    public let command: HardwareCommand
    public let inhibitCharging: Bool
    public let acknowledgedAt: TimeInterval
    public let status: HardwareAcknowledgementStatus
    public let simulated = true
    public let executionAuthorized = false
}

public enum ChargingPermission: String, Encodable, Sendable {
    case systemManaged, allowed, inhibited, unknown
}
public enum AdapterSupplyMode: String, Encodable, Sendable {
    case systemManaged, forcedBattery, unknown
}

public struct HardwareReadback: Encodable, Sendable {
    public let backendID: UUID
    public let kind: HardwareBackendKind
    public let acquiredAt: TimeInterval
    public let snapshot: BatterySnapshot
    public let chargingPermission: ChargingPermission
    public let supplyMode: AdapterSupplyMode
    public let appliedRequestID: UUID?
    public let revision: Int?
    public let executionAuthorized = false
}

// A local, typed contract, not an IPC protocol. No arbitrary SMC keys,
// register addresses, executable commands, or untrusted authorization fields.
// Mock backend is driven by a single serialized caller.
public protocol BatteryBackend {
    var kind: HardwareBackendKind { get }
    mutating func execute(_ request: HardwareRequest, now: TimeInterval) throws -> HardwareAcknowledgement
    mutating func readback(now: TimeInterval) throws -> HardwareReadback
}

public struct ReadOnlyBackend: BatteryBackend {
    public let kind: HardwareBackendKind = .readOnly
    private let id = UUID()
    private let reader: any BatteryReading
    private var lastNow: TimeInterval?
    public init(reader: any BatteryReading = SystemBatteryReader()) {
        self.reader = reader
    }
    public mutating func execute(_ request: HardwareRequest, now: TimeInterval) throws -> HardwareAcknowledgement {
        throw HardwareError.controlUnavailable
    }
    public mutating func readback(now: TimeInterval) throws -> HardwareReadback {
        guard now.isFinite, now >= 0, lastNow.map({ now >= $0 }) ?? true else {
            throw HardwareError.invalidClock
        }
        lastNow = now
        return .init(backendID: id, kind: kind, acquiredAt: now, snapshot: reader.snapshot(),
                     chargingPermission: .unknown, supplyMode: .unknown,
                     appliedRequestID: nil, revision: nil)
    }
}

public enum BackendResolver {
    // Research candidates are never executable backend selectors.
    // Even a mock compatibility report does not implicitly opt into mutation.
    public static func production(for report: HardwareCompatibilityReport,
                                  reader: any BatteryReading = SystemBatteryReader()) -> ReadOnlyBackend {
        ReadOnlyBackend(reader: reader)
    }
}

// A successful acknowledgement alone is not proof of the commanded state.
// This verifier recognizes mock evidence only and cannot authorize real writes.
public enum HardwareReadbackVerifier {
    public static func confirms(_ request: HardwareRequest, acknowledgement: HardwareAcknowledgement,
                                readback: HardwareReadback, now: TimeInterval) -> Bool {
        guard acknowledgement.status == .acknowledged,
              acknowledgement.requestID == request.id,
              acknowledgement.command == request.command,
              acknowledgement.inhibitCharging == request.inhibitCharging,
              readback.kind == .mock, readback.snapshot.source == .mock,
              readback.backendID == acknowledgement.backendID,
              readback.appliedRequestID == request.id, let revision = readback.revision, revision > 0,
              acknowledgement.acknowledgedAt.isFinite, acknowledgement.acknowledgedAt >= 0,
              readback.acquiredAt.isFinite, now.isFinite, readback.acquiredAt > acknowledgement.acknowledgedAt,
              readback.acquiredAt <= now, now - acknowledgement.acknowledgedAt < 10,
              readback.snapshot.presence == .present,
              readback.snapshot.chargePercent != nil,
              readback.snapshot.adapterConnection == .connected else { return false }
        switch request.command {
        case .allowCharging:
            return !request.inhibitCharging && readback.chargingPermission == .allowed &&
                readback.supplyMode == .systemManaged
        case .inhibitCharging:
            return readback.chargingPermission == .inhibited && readback.supplyMode == .systemManaged
        case .forceDischarge:
            return !request.inhibitCharging && readback.chargingPermission == .inhibited &&
                readback.supplyMode == .forcedBattery
        case .restoreAdapter:
            return readback.supplyMode == .systemManaged &&
                (!request.inhibitCharging || readback.chargingPermission == .inhibited)
        case .restoreSystem:
            return !request.inhibitCharging && readback.supplyMode == .systemManaged &&
                readback.chargingPermission == .systemManaged
        }
    }
}

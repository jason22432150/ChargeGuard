import Foundation
import ChargeGuardCore
import ChargeGuardMonitoring

public enum ChargeControllerSource: String, CaseIterable, Encodable, Sendable {
    case appleNativeChargeLimit
    case optimizedBatteryCharging
    case batteryHealthManagement
    case thirdPartyController
}

public enum ControllerInspectionState: String, Encodable, Equatable, Sendable {
    case notInspectable
    case notInspected
}

public enum DocumentedPlatformGate: String, Encodable, Equatable, Sendable {
    case met
    case notMet
    case unknown
}

public enum ControllerEvidenceReason: String, Encodable, Equatable, Sendable {
    case settingStateNotExposedByDocumentedPublicAPI
    case processInventoryNotCollected
    case hostIdentityChanged
}

public struct ChargeControllerEvidence: Encodable, Equatable, Sendable {
    public let source: ChargeControllerSource
    public let inspection: ControllerInspectionState
    // A nil active state means no claim is made about whether this controller is enabled.
    public let active: Bool?
    // This gate covers only the documented OS/architecture requirements;
    // it is not a complete model-family or physical-machine qualification.
    public let documentedPlatformGate: DocumentedPlatformGate
    public let reason: ControllerEvidenceReason
}

public enum PowerSourceObservationState: String, Encodable, Equatable, Sendable {
    case simulated
    case unavailable
    case noBattery
    case unknown
    case externalPowerCharging
    case externalPowerNotChargingBelowFull
    case externalPowerNotChargingAtFull
    case externalPowerNotChargingUnknownLevel
    case batteryDischarging
    case batteryDischargingWithAdapterConnected
    case contradictory
}

public enum ControllerConflictKind: String, Encodable, Equatable, Sendable {
    case chargingWhileUsingBatteryPower
    case adapterDisconnectedWhileUsingAdapterPower
}

public struct ControllerConflictFinding: Encodable, Equatable, Sendable {
    public let kind: ControllerConflictKind
    public let severity: String
    public let blocksControl: Bool

    fileprivate init(_ kind: ControllerConflictKind) {
        self.kind = kind
        self.severity = "warning"
        self.blocksControl = true
    }
}

public enum ChargeControlCapability: String, CaseIterable, Encodable, Sendable {
    case readBattery
    case readPowerSource
    case inspectNativeChargeLimit
    case inspectOptimizedBatteryCharging
    case inspectBatteryHealthManagement
    case inspectThirdPartyController
    case setNativeChargeLimit
    case inhibitCharging
    case forceDischarge
    case switchAdapterSupply
    case restoreOriginalSettings
}

public enum ChargeControlCapabilityState: String, Encodable, Equatable, Sendable {
    case observed
    case simulated
    case unsupported
    case unknown
    case notInspectable
    case notInspected
    case notImplemented
}

public struct ChargeControlCapabilityEvidence: Encodable, Equatable, Sendable {
    public let capability: ChargeControlCapability
    public let state: ChargeControlCapabilityState
    public let controlAuthorized: Bool

    fileprivate init(_ capability: ChargeControlCapability, _ state: ChargeControlCapabilityState) {
        self.capability = capability
        self.state = state
        self.controlAuthorized = false
    }
}

public struct ControllerConflictReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let revision = "CG-P08-005-v1"
    public let host: HostIdentity
    public let identityConsistent: Bool
    public let snapshot: BatterySnapshot
    public let controllers: [ChargeControllerEvidence]
    public let powerObservation: PowerSourceObservationState
    public let conflicts: [ControllerConflictFinding]
    public let capabilities: [ChargeControlCapabilityEvidence]
    public let physicalMachineVerified = false
    public let executionAuthorized = false
}

private struct ParsedMacOSVersion {
    private let values: [Int]

    init?(_ raw: String) {
        guard raw.utf8.count <= 32 else { return nil }
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts.allSatisfy({ $0 == "0" || !$0.hasPrefix("0") }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]),
              major > 0, minor >= 0, patch >= 0 else { return nil }
        values = [major, minor, patch]
    }

    func isAtLeast(_ major: Int, _ minor: Int, _ patch: Int) -> Bool {
        if values[0] != major { return values[0] > major }
        if values[1] != minor { return values[1] > minor }
        return values[2] >= patch
    }
}

public enum ControllerConflictDiagnostics {
    public static func collect() -> ControllerConflictReport {
        collect(reader: SystemBatteryReader(), hostReader: HostIdentityReader.read)
    }

    static func collect(reader: any BatteryReading,
                        hostReader: () -> HostIdentity) -> ControllerConflictReport {
        let before = hostReader()
        let snapshot = reader.snapshot()
        let after = hostReader()
        return assess(host: before, snapshot: snapshot, identityConsistent: before == after)
    }

    public static func assess(host: HostIdentity, snapshot: BatterySnapshot,
                              identityConsistent: Bool = true) -> ControllerConflictReport {
        let controllers = ChargeControllerSource.allCases.map {
            controllerEvidence($0, host: host, identityConsistent: identityConsistent)
        }
        let (powerObservation, conflicts) = observePower(snapshot)
        let capabilities = ChargeControlCapability.allCases.map {
            capabilityEvidence($0, host: host, snapshot: snapshot)
        }
        return .init(host: host, identityConsistent: identityConsistent, snapshot: snapshot,
                     controllers: controllers, powerObservation: powerObservation,
                     conflicts: conflicts, capabilities: capabilities)
    }

    private static func controllerEvidence(_ source: ChargeControllerSource, host: HostIdentity,
                                           identityConsistent: Bool) -> ChargeControllerEvidence {
        let gate = identityConsistent ? platformGate(source, host: host) : .unknown
        let reason: ControllerEvidenceReason
        let inspection: ControllerInspectionState
        switch source {
        case .thirdPartyController:
            inspection = .notInspected
            reason = .processInventoryNotCollected
        case .appleNativeChargeLimit, .optimizedBatteryCharging, .batteryHealthManagement:
            inspection = .notInspectable
            reason = identityConsistent ? .settingStateNotExposedByDocumentedPublicAPI : .hostIdentityChanged
        }
        return .init(source: source, inspection: inspection, active: nil,
                     documentedPlatformGate: gate, reason: reason)
    }

    private static func platformGate(_ source: ChargeControllerSource,
                                     host: HostIdentity) -> DocumentedPlatformGate {
        guard host.platform == .macOS, let version = ParsedMacOSVersion(host.osVersion) else {
            return .unknown
        }
        switch source {
        case .appleNativeChargeLimit:
            guard host.hardwareArchitecture != .unknown else { return .unknown }
            return host.hardwareArchitecture == .arm64 && version.isAtLeast(26, 4, 0) ? .met : .notMet
        case .optimizedBatteryCharging:
            return version.isAtLeast(11, 0, 0) ? .met : .notMet
        case .batteryHealthManagement:
            switch host.hardwareArchitecture {
            case .x86_64:
                return version.isAtLeast(10, 15, 5) ? .met : .notMet
            case .arm64, .unknown:
                return .unknown
            }
        case .thirdPartyController:
            return .unknown
        }
    }

    private static func observePower(_ snapshot: BatterySnapshot)
        -> (PowerSourceObservationState, [ControllerConflictFinding]) {
        guard snapshot.source != .mock else { return (.simulated, []) }
        guard snapshot.source == .ioPowerSources else { return (.unavailable, []) }
        guard snapshot.presence != .absent else { return (.noBattery, []) }
        guard snapshot.presence == .present else { return (.unknown, []) }

        var conflicts: [ControllerConflictFinding] = []
        if snapshot.powerSource == .adapter && snapshot.adapterConnection == .disconnected {
            conflicts.append(.init(.adapterDisconnectedWhileUsingAdapterPower))
        }
        switch snapshot.powerSource {
        case .battery:
            if snapshot.isCharging == true {
                conflicts.append(.init(.chargingWhileUsingBatteryPower))
                return (.contradictory, conflicts)
            }
            if snapshot.adapterConnection == .connected {
                return (.batteryDischargingWithAdapterConnected, conflicts)
            }
            return (.batteryDischarging, conflicts)
        case .adapter:
            if snapshot.adapterConnection == .disconnected { return (.contradictory, conflicts) }
            if snapshot.isCharging == true { return (.externalPowerCharging, conflicts) }
            guard snapshot.isCharging == false else { return (.externalPowerNotChargingUnknownLevel, conflicts) }
            guard let percent = snapshot.chargePercent else {
                return (.externalPowerNotChargingUnknownLevel, conflicts)
            }
            return (percent < 100 ? .externalPowerNotChargingBelowFull : .externalPowerNotChargingAtFull, conflicts)
        case .unknown:
            return (.unknown, conflicts)
        }
    }

    private static func capabilityEvidence(_ capability: ChargeControlCapability,
                                           host: HostIdentity,
                                           snapshot: BatterySnapshot) -> ChargeControlCapabilityEvidence {
        let state: ChargeControlCapabilityState
        switch capability {
        case .readBattery:
            if snapshot.source == .mock {
                state = .simulated
            } else if snapshot.source == .unsupported || host.platform != .macOS ||
                        snapshot.presence == .absent {
                state = .unsupported
            } else if snapshot.presence == .present && snapshot.chargePercent != nil {
                state = .observed
            } else {
                state = .unknown
            }
        case .readPowerSource:
            if snapshot.source == .mock {
                state = .simulated
            } else if snapshot.source == .unsupported || host.platform != .macOS ||
                        snapshot.presence == .absent {
                state = .unsupported
            } else if snapshot.presence == .present && snapshot.powerSource != .unknown {
                state = .observed
            } else {
                state = .unknown
            }
        case .inspectNativeChargeLimit, .inspectOptimizedBatteryCharging,
             .inspectBatteryHealthManagement:
            state = .notInspectable
        case .inspectThirdPartyController:
            state = .notInspected
        case .setNativeChargeLimit, .inhibitCharging, .forceDischarge,
             .switchAdapterSupply, .restoreOriginalSettings:
            state = .notImplemented
        }
        return .init(capability, state)
    }
}

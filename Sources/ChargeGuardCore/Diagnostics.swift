import Foundation

// IOPS health category, not System Settings maximum capacity or a percentage.
public enum SystemBatteryHealth: String, Encodable, Sendable {
    case good, fair, poor
    public static func parse(_ value: String?) -> Self? {
        switch value {
        case "Good": return .good
        case "Fair": return .fair
        case "Poor": return .poor
        default: return nil
        }
    }
}

public enum Architecture: String, Encodable, Sendable {
    case arm64, x86_64, unknown
}
public enum Platform: String, Encodable, Sendable {
    case macOS, unsupported
}

public struct HostIdentity: Encodable, Equatable, Sendable {
    public let platform: Platform
    public let osVersion: String
    public let osBuild: String?
    public let model: String?
    public let processArchitecture: Architecture
    public let hardwareArchitecture: Architecture
    public let translated: Bool?

    public init(platform: Platform, osVersion: String, osBuild: String? = nil,
                model: String? = nil, processArchitecture: Architecture,
                arm64Available: Bool?, translated: Bool?) {
        self.platform = platform
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.model = model
        self.processArchitecture = processArchitecture
        self.translated = translated
        if platform != .macOS {
            hardwareArchitecture = .unknown
        } else if processArchitecture == .arm64 || translated == true || arm64Available == true {
            hardwareArchitecture = .arm64
        } else if processArchitecture == .x86_64 && arm64Available == false && translated != true {
            hardwareArchitecture = .x86_64
        } else {
            hardwareArchitecture = .unknown
        }
    }
}

public enum Capability: String, CaseIterable, Encodable, Sendable {
    case readBattery, inhibitCharge, allowCharge, restoreSystem, forceDischarge
    case restoreAdapter, hardwareLimit, thermalHold, sleepHandling, magSafeLED
}
public enum CapabilityEvidence: String, Encodable, Sendable {
    case observed, simulated, unsupported, unknown
}

public struct CapabilityRecord: Encodable, Equatable, Sendable {
    public let capability: Capability
    public let evidence: CapabilityEvidence
    // No P01 path may authorize hardware control.
    public let controlAuthorized: Bool
    public init(capability: Capability, evidence: CapabilityEvidence) {
        self.capability = capability
        self.evidence = evidence
        self.controlAuthorized = false
    }
}
public enum DiagnosticCode: String, Encodable, Sendable {
    case unsupportedPlatform, mockData, noInternalBattery, batteryPresenceUnknown
    case chargePercentUnavailable, powerSourceUnknown, chargingStateUnknown
    case registryDetailsUnavailable, registryDetailsUnverified, systemHealthUnavailable
    case hardwareArchitectureUnknown, translatedProcess, controlNotImplemented
}
public enum DiagnosticSeverity: String, Encodable, Sendable {
    case info, warning
}
public struct DiagnosticRecord: Encodable, Equatable, Sendable {
    public let code: DiagnosticCode
    public let severity: DiagnosticSeverity
    public init(_ code: DiagnosticCode, _ severity: DiagnosticSeverity) {
        self.code = code
        self.severity = severity
    }
}

public struct DiagnosticReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let host: HostIdentity
    public let snapshot: BatterySnapshot
    public let capabilities: [CapabilityRecord]
    public let diagnostics: [DiagnosticRecord]

    public init(host: HostIdentity, snapshot: BatterySnapshot) {
        self.host = host
        self.snapshot = snapshot
        var records: [DiagnosticRecord] = []
        var read: CapabilityEvidence = .unknown
        if snapshot.source == .mock {
            read = .simulated
            records.append(.init(.mockData, .info))
        } else if host.platform != .macOS || snapshot.source == .unsupported {
            read = .unsupported
            records.append(.init(.unsupportedPlatform, .warning))
        } else if snapshot.presence == .absent {
            read = .unsupported
        } else if snapshot.presence == .present, snapshot.chargePercent != nil {
            read = .observed
        }
        if snapshot.presence == .absent {
            records.append(.init(.noInternalBattery, .info))
        } else if snapshot.presence == .unknown {
            records.append(.init(.batteryPresenceUnknown, .warning))
        } else {
            if snapshot.chargePercent == nil { records.append(.init(.chargePercentUnavailable, .warning)) }
            if snapshot.powerSource == .unknown { records.append(.init(.powerSourceUnknown, .warning)) }
            if snapshot.isCharging == nil { records.append(.init(.chargingStateUnknown, .warning)) }
            records.append(.init(snapshot.details == nil ? .registryDetailsUnavailable : .registryDetailsUnverified, .info))
            if snapshot.systemHealth == nil { records.append(.init(.systemHealthUnavailable, .info)) }
        }
        if host.hardwareArchitecture == .unknown { records.append(.init(.hardwareArchitectureUnknown, .info)) }
        if host.translated == true { records.append(.init(.translatedProcess, .info)) }
        records.append(.init(.controlNotImplemented, .info))
        diagnostics = records
        capabilities = Capability.allCases.map { capability in
            let evidence: CapabilityEvidence
            if capability == .readBattery {
                evidence = read
            } else if snapshot.source != .mock && (host.platform != .macOS || snapshot.presence == .absent) {
                evidence = .unsupported
            } else {
                evidence = .unknown
            }
            return CapabilityRecord(capability: capability, evidence: evidence)
        }
    }
}

public struct MonitorLogRecord: Encodable, Sendable {
    public let timestamp: Date
    public let event: MonitorReason
    public let freshness: Freshness
    public let presence: BatteryPresence?
    public let source: ReadingSource?
    public init(update: MonitorUpdate, timestamp: Date = Date()) {
        self.timestamp = timestamp
        self.event = update.reason
        self.freshness = update.freshness
        self.presence = update.snapshot?.presence
        self.source = update.snapshot?.source
    }
}

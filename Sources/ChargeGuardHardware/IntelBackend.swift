import Foundation
import ChargeGuardCore
import ChargeGuardMonitoring

public enum IntelChipModelEvidence: String, Encodable, Sendable {
    case t2Expected, nonT2Expected, unknown
}

// Deliberately bounded exact model identifiers, not numeric ranges or a
// probe of the physical security chip. Other Intel Macs remain unknown.
public enum IntelModelCatalog {
    public static let revision = "CG-P04-006-v1"
    private static let t2: Set<String> = [
        "MacBookPro15,1", "MacBookPro15,2", "MacBookPro15,3", "MacBookPro15,4",
        "MacBookPro16,1", "MacBookPro16,2", "MacBookPro16,3", "MacBookPro16,4",
        "MacBookAir8,1", "MacBookAir8,2", "MacBookAir9,1"
    ]
    // Selected 2016–2017 MacBook Pro models, not a complete non-T2 inventory.
    private static let nonT2: Set<String> = [
        "MacBookPro13,1", "MacBookPro13,2", "MacBookPro13,3",
        "MacBookPro14,1", "MacBookPro14,2", "MacBookPro14,3"
    ]
    public static func classify(_ identity: HardwareIdentity) -> IntelChipModelEvidence {
        guard identity.architecture == .x86_64 else { return .unknown }
        if t2.contains(identity.model) { return .t2Expected }
        if nonT2.contains(identity.model) { return .nonT2Expected }
        return .unknown
    }
}
public enum IntelProfile: String, Encodable, Sendable {
    case t2SMCResearch, nonT2SMCResearch, readOnlyFallback
}
public enum IntelProfileReason: String, Encodable, Sendable {
    case t2ModelCandidate, nonT2ModelCandidate, unknownModel
    case wrongArchitecture, unsupportedOrIncomplete, identityChanged, simulatedSource
}
public struct IntelAssessment: Encodable, Sendable {
    public let profile: IntelProfile
    public let reason: IntelProfileReason
    public let compatibility: HardwareCompatibilityReport
    public let chipModelEvidence: IntelChipModelEvidence
    public let modelCatalogRevision = IntelModelCatalog.revision
    public let actualT2Present: Bool? = nil
    public let firmwareVersion: String? = nil
    public let smcKeyReadAvailable = false
    public let smcWriteAvailable = false
    public let physicalMachineVerified = false
    public let executionAuthorized = false
}
public enum IntelCapabilities {
    public static func assess(host: HostIdentity, snapshot: BatterySnapshot,
                              hostAfterRead: HostIdentity) -> IntelAssessment {
        let report = CompatibilityMatrix.evaluate(host: host, snapshot: snapshot)
        func result(_ profile: IntelProfile, _ reason: IntelProfileReason,
                    evidence: IntelChipModelEvidence = .unknown) -> IntelAssessment {
            .init(profile: profile, reason: reason, compatibility: report, chipModelEvidence: evidence)
        }
        guard snapshot.source != .mock else { return result(.readOnlyFallback, .simulatedSource) }
        guard host == hostAfterRead else { return result(.readOnlyFallback, .identityChanged) }
        guard host.platform == .macOS, host.hardwareArchitecture == .x86_64,
              host.processArchitecture == .x86_64, host.translated != true else {
            return result(.readOnlyFallback, .wrongArchitecture)
        }
        guard let identity = report.identity, report.environment == .batteryPresentUnverified,
              report.candidate == .intelSMCResearch, snapshot.source == .ioPowerSources else {
            return result(.readOnlyFallback, .unsupportedOrIncomplete)
        }
        switch IntelModelCatalog.classify(identity) {
        case .t2Expected: return result(.t2SMCResearch, .t2ModelCandidate, evidence: .t2Expected)
        case .nonT2Expected: return result(.nonT2SMCResearch, .nonT2ModelCandidate, evidence: .nonT2Expected)
        case .unknown: return result(.readOnlyFallback, .unknownModel)
        }
    }
}
public struct IntelDiagnosticReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let assessment: IntelAssessment
    public let readback: HardwareReadback
    public let smc: SMCDiagnosticReport?
    public let executionAuthorized = false
}

// No native T2/SMC user client, firmware operation, or write implementation.
public struct IntelBackend: BatteryBackend {
    public let kind: HardwareBackendKind = .readOnly
    private var backend: ReadOnlyBackend
    private let hostReader: () -> HostIdentity
    private let smcDiscovery: () -> SMCDiagnosticReport

    public init() {
        self.init(reader: SystemBatteryReader(), hostReader: HostIdentityReader.read,
                  smcDiscovery: SMCReadOnlyClient.system)
    }
    init(reader: any BatteryReading, hostReader: @escaping () -> HostIdentity,
         smcDiscovery: @escaping () -> SMCDiagnosticReport) {
        backend = ReadOnlyBackend(reader: reader)
        self.hostReader = hostReader
        self.smcDiscovery = smcDiscovery
    }
    public mutating func execute(_ request: HardwareRequest, now: TimeInterval) throws -> HardwareAcknowledgement {
        throw HardwareError.controlUnavailable
    }
    public mutating func readback(now: TimeInterval) throws -> HardwareReadback {
        try backend.readback(now: now)
    }
    public mutating func diagnose(now: TimeInterval) throws -> IntelDiagnosticReport {
        let before = hostReader()
        let read = try readback(now: now)
        let after = hostReader()
        let assessment = IntelCapabilities.assess(host: before, snapshot: read.snapshot, hostAfterRead: after)
        var smc: SMCDiagnosticReport?
        if assessment.profile != .readOnlyFallback {
            let observed = smcDiscovery()
            if observed.source == .registryDiscovery && observed.service != .simulated {
                smc = observed
            }
        }
        return .init(assessment: assessment, readback: read, smc: smc)
    }
}

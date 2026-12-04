import Foundation
import ChargeGuardCore
import ChargeGuardMonitoring

public enum AppleSiliconProfile: String, Encodable, Sendable {
    case nativeLimitResearch, legacySMCResearch, readOnlyFallback
}

public enum AppleSiliconProfileReason: String, Encodable, Sendable {
    case nativeLimitCandidate, legacyCandidate, wrongArchitecture
    case unsupportedOrIncomplete, identityChanged, simulatedSource
}

public struct AppleSiliconAssessment: Encodable, Sendable {
    public let profile: AppleSiliconProfile
    public let reason: AppleSiliconProfileReason
    public let compatibility: HardwareCompatibilityReport
    // Neither the current native setting nor firmware semantics have been read.
    public let nativeLimitPercent: Int? = nil
    public let firmwareVersion: String? = nil
    public let nativeLimitReadAvailable = false
    public let nativeLimitWriteAvailable = false
    public let smcKeyReadAvailable = false
    public let physicalMachineVerified = false
    public let executionAuthorized = false
}

public enum AppleSiliconCapabilities {
    public static func assess(host: HostIdentity, snapshot: BatterySnapshot,
                              hostAfterRead: HostIdentity) -> AppleSiliconAssessment {
        let report = CompatibilityMatrix.evaluate(host: host, snapshot: snapshot)
        func result(_ profile: AppleSiliconProfile, _ reason: AppleSiliconProfileReason) -> AppleSiliconAssessment {
            .init(profile: profile, reason: reason, compatibility: report)
        }
        guard snapshot.source != .mock else { return result(.readOnlyFallback, .simulatedSource) }
        // Comparing two observations detects a changed diagnostic identity,
        // not machine attestation or a guarantee of physical continuity.
        guard host == hostAfterRead else { return result(.readOnlyFallback, .identityChanged) }
        guard host.platform == .macOS, host.hardwareArchitecture == .arm64 else {
            return result(.readOnlyFallback, .wrongArchitecture)
        }
        guard report.identity?.architecture == .arm64,
              report.environment == .batteryPresentUnverified,
              snapshot.source == .ioPowerSources else {
            return result(.readOnlyFallback, .unsupportedOrIncomplete)
        }
        switch report.candidate {
        case .appleSiliconNativeLimitResearch: return result(.nativeLimitResearch, .nativeLimitCandidate)
        case .appleSiliconLegacyResearch: return result(.legacySMCResearch, .legacyCandidate)
        default: return result(.readOnlyFallback, .unsupportedOrIncomplete)
        }
    }
}

public struct AppleSiliconDiagnosticReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let assessment: AppleSiliconAssessment
    public let readback: HardwareReadback
    // Registry service discovery only; nil means discovery was not attempted.
    public let smc: SMCDiagnosticReport?
    public let executionAuthorized = false
}

// Architecture-specific diagnostic adapter. Reuses the public read-only
// monitoring path. No private SMC/native charge-limit protocol is linked.
// As with ReadOnlyBackend, the caller must serialize access to this value.
public struct AppleSiliconBackend: BatteryBackend {
    public let kind: HardwareBackendKind = .readOnly
    private var backend: ReadOnlyBackend
    private let hostReader: () -> HostIdentity
    private let smcDiscovery: () -> SMCDiagnosticReport

    public init() {
        self.init(reader: SystemBatteryReader(), hostReader: HostIdentityReader.read,
                  smcDiscovery: SMCReadOnlyClient.system)
    }

    // Internal injection for tests; production callers use public init.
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

    public mutating func diagnose(now: TimeInterval) throws -> AppleSiliconDiagnosticReport {
        let before = hostReader()
        let read = try readback(now: now)
        let after = hostReader()
        let assessment = AppleSiliconCapabilities.assess(host: before, snapshot: read.snapshot,
                                                        hostAfterRead: after)
        // A fallback cannot be promoted by a registry service being present.
        // A simulation result cannot be attached as native SMC evidence.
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

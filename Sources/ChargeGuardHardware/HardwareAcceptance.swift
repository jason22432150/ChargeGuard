import Foundation
import ChargeGuardCore
import ChargeGuardMonitoring

public enum AcceptanceProfile: String, Encodable, Sendable {
    case appleSiliconNativeResearch, appleSiliconLegacyResearch
    case intelT2Research, intelNonT2Research, readOnlyFallback
}
public enum AcceptanceReason: String, Encodable, Sendable {
    case researchCandidate, identityChanged, simulatedSource, fallback
}
public enum PhysicalControlBlocker: String, CaseIterable, Encodable, Sendable {
    case nativeControlImplementationMissing
    case modelAndFirmwareEvidenceMissing
    case independentPhysicalReadbackMissing
    case originalSystemStateAndRestorationUnverified
    case productionPeerAuthenticationMissing
    case protectedSingleWriterAndCrashRecoveryUnverified
    case competingControllerDetectionMissing
    case physicalAcceptanceNotPerformed
    case explicitOperatorAuthorizationRequired
}
public struct HardwareAcceptanceReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let revision = "CG-P04-010-v1"
    public let profile: AcceptanceProfile
    public let reason: AcceptanceReason
    public let identityConsistent: Bool
    public let diagnostic: DiagnosticReport
    public let compatibility: HardwareCompatibilityReport
    public let appleSilicon: AppleSiliconAssessment?
    public let intel: IntelAssessment?
    public let smc: SMCDiagnosticReport?
    public let blockers = PhysicalControlBlocker.allCases
    public let nativeControlImplemented = false
    public let physicalMachineVerified = false
    public let executionAuthorized = false
}

// A collection of local observations, not a signed hardware attestation.
// One battery snapshot feeds every assessment. Recheck identity after service
// discovery; discard the architecture-specific results if it changed.
public enum HardwareAcceptance {
    public static func collect() -> HardwareAcceptanceReport {
        collect(reader: SystemBatteryReader(), hostReader: HostIdentityReader.read,
                smcDiscovery: SMCReadOnlyClient.system)
    }

    internal static func collect(reader: any BatteryReading, hostReader: () -> HostIdentity,
                                 smcDiscovery: () -> SMCDiagnosticReport) -> HardwareAcceptanceReport {
        let before = hostReader()
        let battery = reader.snapshot()
        let after = hostReader()
        let basic = DiagnosticReport(host: before, snapshot: battery)
        let compatibility = CompatibilityMatrix.evaluate(host: before, snapshot: battery)
        func fallback(_ reason: AcceptanceReason, consistent: Bool) -> HardwareAcceptanceReport {
            .init(profile: .readOnlyFallback, reason: reason, identityConsistent: consistent,
                  diagnostic: basic, compatibility: compatibility, appleSilicon: nil, intel: nil, smc: nil)
        }
        guard before == after else { return fallback(.identityChanged, consistent: false) }
        guard battery.source != .mock else { return fallback(.simulatedSource, consistent: true) }
        var arm: AppleSiliconAssessment?
        var intel: IntelAssessment?
        var profile: AcceptanceProfile = .readOnlyFallback
        switch before.hardwareArchitecture {
        case .arm64:
            let a = AppleSiliconCapabilities.assess(host: before, snapshot: battery, hostAfterRead: after)
            arm = a
            switch a.profile {
            case .nativeLimitResearch: profile = .appleSiliconNativeResearch
            case .legacySMCResearch: profile = .appleSiliconLegacyResearch
            case .readOnlyFallback: break
            }
        case .x86_64:
            let a = IntelCapabilities.assess(host: before, snapshot: battery, hostAfterRead: after)
            intel = a
            switch a.profile {
            case .t2SMCResearch: profile = .intelT2Research
            case .nonT2SMCResearch: profile = .intelNonT2Research
            case .readOnlyFallback: break
            }
        case .unknown: break
        }
        var smc: SMCDiagnosticReport?
        if profile != .readOnlyFallback {
            let result = smcDiscovery()
            if result.source == .registryDiscovery && result.service != .simulated {
                smc = result
            }
            guard hostReader() == before else { return fallback(.identityChanged, consistent: false) }
        }
        return .init(profile: profile, reason: profile == .readOnlyFallback ? .fallback : .researchCandidate,
                     identityConsistent: true, diagnostic: basic, compatibility: compatibility,
                     appleSilicon: arm, intel: intel, smc: smc)
    }
}

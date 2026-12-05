import Foundation
import ChargeGuardCore
import ChargeGuardMonitoring

public enum MagSafeModelEvidence: String, Encodable, Sendable {
    case magSafe2Candidate, magSafe3Candidate, usbCOnlyCatalog, unknown
}
public enum MagSafeAssessmentReason: String, Encodable, Sendable {
    case catalogCandidate, usbCOnly, unlistedModel, identityChanged, simulatedSource, incompatibleHost
}
public struct MagSafeDiagnosticReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let catalogRevision = "CG-P05-009-v1"
    public let compatibility: HardwareCompatibilityReport
    public let modelEvidence: MagSafeModelEvidence
    public let reason: MagSafeAssessmentReason
    // Model port evidence does not establish current cable or LED state.
    public let connectedCable: String? = nil
    public let observedLED: String? = nil
    public let nativeLEDReadAvailable = false
    public let nativeLEDWriteAvailable = false
    public let physicalMachineVerified = false
    public let executionAuthorized = false
}

public enum MagSafeDiagnostics {
    // Deliberately limited exact IDs: see the catalog sources in the task doc.
    private static let third: Set<String> = [
        "MacBookPro18,1", "MacBookPro18,2", "MacBookPro18,3", "MacBookPro18,4",
        "Mac14,5", "Mac14,9", "Mac14,6", "Mac14,10", "Mac14,2", "Mac14,15"
    ]
    private static let second: Set<String> = [
        "MacBookAir7,1", "MacBookAir7,2", "MacBookPro11,1", "MacBookPro11,2", "MacBookPro11,3"
    ]
    private static let usbIntel: Set<String> = ["MacBookPro15,1", "MacBookPro16,1", "MacBookAir9,1"]
    private static let usbARM: Set<String> = ["MacBookAir10,1", "MacBookPro17,1", "Mac14,7"]

    public static func assess(host: HostIdentity, snapshot: BatterySnapshot,
                              hostAfterRead: HostIdentity) -> MagSafeDiagnosticReport {
        let c = CompatibilityMatrix.evaluate(host: host, snapshot: snapshot)
        func result(_ evidence: MagSafeModelEvidence, _ reason: MagSafeAssessmentReason) -> MagSafeDiagnosticReport {
            .init(compatibility: c, modelEvidence: evidence, reason: reason)
        }
        guard host == hostAfterRead else { return result(.unknown, .identityChanged) }
        guard snapshot.source != .mock else { return result(.unknown, .simulatedSource) }
        guard let id = c.identity, c.environment == .batteryPresentUnverified,
              c.candidate != .readOnly else { return result(.unknown, .incompatibleHost) }
        if id.architecture == .arm64 {
            if third.contains(id.model) { return result(.magSafe3Candidate, .catalogCandidate) }
            if usbARM.contains(id.model) { return result(.usbCOnlyCatalog, .usbCOnly) }
        } else if id.architecture == .x86_64 {
            if second.contains(id.model) { return result(.magSafe2Candidate, .catalogCandidate) }
            if usbIntel.contains(id.model) { return result(.usbCOnlyCatalog, .usbCOnly) }
        }
        return result(.unknown, .unlistedModel)
    }
    public static func system() -> MagSafeDiagnosticReport {
        let before = HostIdentityReader.read()
        let snapshot = SystemBatteryReader().snapshot()
        return assess(host: before, snapshot: snapshot, hostAfterRead: HostIdentityReader.read())
    }
}

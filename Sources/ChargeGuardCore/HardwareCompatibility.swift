import Foundation

// An identity binding is a research index, not attestation or a capability
// grant. Firmware evidence is unavailable in this version.
public struct HardwareIdentity: Encodable, Equatable, Sendable {
    public let architecture: Architecture
    public let model: String
    public let osVersion: String
    public let osBuild: String
    public let evidenceRevision = "CG-P04-002-v1"

    public init?(host: HostIdentity) {
        guard host.platform == .macOS, host.hardwareArchitecture != .unknown,
              let model = host.model, let build = host.osBuild,
              Self.safe(model), Self.safe(build),
              SystemVersion(host.osVersion) != nil else { return nil }
        // Reject contradictory process/translation evidence. A missing flag
        // cannot establish a physical machine or an authenticated identity.
        if host.translated == true &&
            (host.processArchitecture != .x86_64 || host.hardwareArchitecture != .arm64) { return nil }
        if host.processArchitecture == .arm64 && host.hardwareArchitecture != .arm64 { return nil }
        architecture = host.hardwareArchitecture
        self.model = model
        osVersion = host.osVersion
        osBuild = build
    }

    private static func safe(_ s: String) -> Bool {
        (1...128).contains(s.utf8.count) && s.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || [44, 45, 46, 95].contains($0)
        }
    }
}

private struct SystemVersion {
    let major: Int
    let minor: Int
    init?(_ string: String) {
        guard string.utf8.count <= 32 else { return nil }
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]),
              major > 0, minor >= 0, patch >= 0,
              String(major) == String(parts[0]), String(minor) == String(parts[1]), String(patch) == String(parts[2])
        else { return nil }
        self.major = major
        self.minor = minor
    }
    var nativeLimitCandidate: Bool { major > 26 || (major == 26 && minor >= 4) }
}

public enum HardwareEnvironment: String, Encodable, Sendable {
    case simulated, knownVirtualModel, knownDesktopModel, batteryPresentUnverified
    case batteryAbsent, unknown, unsupportedPlatform
}
public enum BackendCandidate: String, Encodable, Sendable {
    case readOnly, mock, appleSiliconLegacyResearch, appleSiliconNativeLimitResearch, intelSMCResearch
}
public enum CompatibilityReason: String, Encodable, Sendable {
    case mockSource, unsupportedPlatform, virtualModel, desktopModel, conflictingEvidence
    case noBattery, unknownBattery, incompleteTelemetry, identityIncomplete, belowDeploymentTarget
    case appleSiliconNativeCandidate, appleSiliconLegacyCandidate, intelCandidate
}
public struct HardwareCapabilityEvidence: Encodable, Sendable {
    public let capability: Capability
    public let evidence: CapabilityEvidence
    public let identity: HardwareIdentity?
    // No imported evidence or actual hardware write path exists.
    public let physicallyVerified = false
    public let controlAuthorized = false
}

public struct HardwareCompatibilityReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let host: HostIdentity
    public let identity: HardwareIdentity?
    public let source: ReadingSource
    public let presence: BatteryPresence
    public let sampledAt: Date
    public let environment: HardwareEnvironment
    public let candidate: BackendCandidate
    public let reason: CompatibilityReason
    public let capabilities: [HardwareCapabilityEvidence]
    public let physicalMachineVerified = false
    public let executionAuthorized = false
}

public enum CompatibilityMatrix {
    public static func evaluate(host: HostIdentity, snapshot: BatterySnapshot) -> HardwareCompatibilityReport {
        // Mock data must not acquire a real-host evidence binding.
        let identity = snapshot.source == .ioPowerSources ? HardwareIdentity(host: host) : nil
        let model = host.model?.lowercased() ?? ""
        let virtual = ["virtualmac", "vmware", "parallels", "virtualbox"].contains { model.hasPrefix($0) }
        let desktop = ["macpro", "imac", "macmini", "macstudio"].contains { model.hasPrefix($0) }
        let environment: HardwareEnvironment
        let candidate: BackendCandidate
        let reason: CompatibilityReason
        let validRead = snapshot.presence == .present && snapshot.chargePercent != nil
        if snapshot.source == .mock {
            (environment, candidate, reason) = (.simulated, .mock, .mockSource)
        } else if host.platform != .macOS || snapshot.source == .unsupported {
            (environment, candidate, reason) = (.unsupportedPlatform, .readOnly, .unsupportedPlatform)
        } else if virtual {
            (environment, candidate, reason) = (.knownVirtualModel, .readOnly, .virtualModel)
        } else if desktop {
            (environment, candidate, reason) = snapshot.presence == .present
                ? (.unknown, .readOnly, .conflictingEvidence)
                : (.knownDesktopModel, .readOnly, .desktopModel)
        } else if snapshot.presence == .absent {
            (environment, candidate, reason) = (.batteryAbsent, .readOnly, .noBattery)
        } else if snapshot.presence == .unknown {
            (environment, candidate, reason) = (.unknown, .readOnly, .unknownBattery)
        } else if !validRead || snapshot.powerSource == .unknown || snapshot.isCharging == nil ||
                    (snapshot.powerSource == .battery && snapshot.isCharging == true) {
            (environment, candidate, reason) = (.batteryPresentUnverified, .readOnly, .incompleteTelemetry)
        } else if let identity, let version = SystemVersion(identity.osVersion) {
            if version.major < 13 {
                (environment, candidate, reason) = (.batteryPresentUnverified, .readOnly, .belowDeploymentTarget)
            } else if identity.architecture == .arm64 {
                (environment, candidate, reason) = version.nativeLimitCandidate
                    ? (.batteryPresentUnverified, .appleSiliconNativeLimitResearch, .appleSiliconNativeCandidate)
                    : (.batteryPresentUnverified, .appleSiliconLegacyResearch, .appleSiliconLegacyCandidate)
            } else {
                (environment, candidate, reason) = (.batteryPresentUnverified, .intelSMCResearch, .intelCandidate)
            }
        } else {
            (environment, candidate, reason) = (.batteryPresentUnverified, .readOnly, .identityIncomplete)
        }
        let capabilities = Capability.allCases.map { capability -> HardwareCapabilityEvidence in
            let evidence: CapabilityEvidence
            if environment == .simulated {
                evidence = capability == .readBattery ? .simulated : .unknown
            } else if environment == .unsupportedPlatform || environment == .batteryAbsent ||
                        (environment == .knownDesktopModel && snapshot.presence == .absent) {
                evidence = .unsupported
            } else if capability == .readBattery && validRead && reason != .conflictingEvidence {
                evidence = .observed
            } else {
                evidence = .unknown
            }
            // No binding for simulated or ambiguous desktop data. Even a
            // complete identity with observed telemetry is not physical proof.
            return .init(capability: capability, evidence: evidence,
                         identity: evidence == .observed ? identity : nil)
        }
        return .init(host: host, identity: identity, source: snapshot.source, presence: snapshot.presence,
                     sampledAt: snapshot.sampledAt, environment: environment, candidate: candidate,
                     reason: reason, capabilities: capabilities)
    }
}

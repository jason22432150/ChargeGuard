import Foundation
import ChargeGuardIPC

// Host-side evidence only. Not Codable and never accepted from IPC payload.
// PID and EUID are sufficient only for isolation of the same-process fixture.
public struct PeerIdentity: Equatable, Sendable {
    public let pid: Int32
    public let effectiveUID: UInt32
    public init(pid: Int32, effectiveUID: UInt32) {
        self.pid = pid
        self.effectiveUID = effectiveUID
    }
}

public enum PermissionScope: String, Encodable, Sendable {
    case denied, statusOnly, simulation
}

public enum PeerAuthorization {
    public static func anonymousTest(peer: PeerIdentity, host: PeerIdentity,
                                     mode: HelperMode) -> PermissionScope {
        guard host.pid > 0, peer == host else { return .denied }
        return mode == .simulation ? .simulation : .statusOnly
    }

    // Production identity and OS-enforced signing are not implemented.
    // No caller-provided "verified" boolean can unlock this path.
    public static func productionScope() -> PermissionScope { .denied }

    public static func permits(_ command: IPCCommand, scope: PermissionScope) -> Bool {
        switch scope {
        case .denied: return false
        case .statusOnly: return command == .getStatus
        case .simulation: return true
        }
    }
}

// Proposed identity configuration, not signing evidence or an authentication
// result. Restrict characters to avoid requirement expression injection.
public struct SigningIdentity: Equatable, Sendable {
    public let teamID: String
    public let bundleID: String
    public init?(teamID: String, bundleID: String) {
        let team = Array(teamID.utf8)
        let bundle = Array(bundleID.utf8)
        guard team.count == 10, team.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }),
              (3...255).contains(bundle.count),
              bundle.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || $0 == 45 || $0 == 46 }),
              bundleID.split(separator: ".", omittingEmptySubsequences: false).count >= 2,
              bundleID.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty })
        else { return nil }
        self.teamID = teamID
        self.bundleID = bundleID
    }
    // Candidate requirement for later OS enforcement, not evaluated here.
    public var candidateRequirement: String {
        "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    }
}

public enum ActiveUserMatch: String, Encodable, Sendable {
    case unknown, mismatch, matches
}

public enum ActiveUserPolicy {
    // A pure comparison; production must obtain the console UID from a
    // trusted OS source and separately enforce signing and operation rights.
    public static func compare(peer: PeerIdentity, consoleUID: UInt32?) -> ActiveUserMatch {
        guard let consoleUID, consoleUID != 0 else { return .unknown }
        return peer.effectiveUID == consoleUID ? .matches : .mismatch
    }
}

import Foundation
import ChargeGuardCore

public enum SettingsStoreError: Error, Equatable, Sendable {
    case unsafeDirectory, unsafeFile, ioFailure, commitUncertain
    case tooLarge, corrupt, unsupportedVersion, revisionConflict, recoveryRequired
}

public struct StoredSettings: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let revision: Int
    public let policy: PolicySettings
    internal init(revision: Int, policy: PolicySettings) {
        schemaVersion = 1
        self.revision = revision
        self.policy = policy
    }
}

public enum SettingsOrigin: String, Encodable, Sendable {
    case defaults, primary, migrated, backupRecovery, damaged
}

public struct SettingsLoad: Encodable, Sendable {
    public let origin: SettingsOrigin
    public let revision: Int
    public let preferences: PolicySettings
    public let needsRepair: Bool
    public let executionAuthorized = false

    // Restored preferences are never runtime authorization. Even a valid
    // persisted enabled=true is a preference, not permission to execute.
    public var safePolicy: PolicySettings {
        .init(enabled: false, limits: preferences.limits,
              aboveLimitMode: preferences.aboveLimitMode,
              sleepChargingMode: preferences.sleepChargingMode,
              thermal: preferences.thermal)
    }
}

public enum SettingsSchema {
    public static let maximumBytes = 16384

    private struct Header: Decodable { let schemaVersion: Int }
    private struct Legacy: Decodable {
        let schemaVersion: Int
        let revision: Int
        let policy: PolicySettings
    }

    // Explicit migration only for the defined v0 envelope. Unknown future
    // versions are never downgraded or silently overwritten.
    public static func decode(_ data: Data) throws -> (settings: StoredSettings, migrated: Bool) {
        guard data.count <= maximumBytes else { throw SettingsStoreError.tooLarge }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else {
            throw SettingsStoreError.corrupt
        }
        switch header.schemaVersion {
        case 1:
            guard let value = try? decoder.decode(StoredSettings.self, from: data),
                  value.revision > 0 else { throw SettingsStoreError.corrupt }
            return (value, false)
        case 0:
            guard let value = try? decoder.decode(Legacy.self, from: data),
                  value.revision > 0 else { throw SettingsStoreError.corrupt }
            let old = value.policy
            let policy = PolicySettings(enabled: false, limits: old.limits,
                aboveLimitMode: old.aboveLimitMode, sleepChargingMode: old.sleepChargingMode,
                thermal: old.thermal)
            return (.init(revision: value.revision, policy: policy), true)
        default: throw SettingsStoreError.unsupportedVersion
        }
    }

    public static func encode(_ value: StoredSettings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= maximumBytes else { throw SettingsStoreError.tooLarge }
        return data
    }
}

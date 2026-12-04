#if os(macOS)
import Foundation
import Darwin
import ChargeGuardCore

// Development-only, single owner / single writer. Caller supplies an existing
// private directory under trusted ancestors. No privileged path or IPC input.
// Directory descriptor pins the opened directory; final components never follow
// symlinks. Same-UID adversaries, ACLs and cross-process writers are not isolated.
public final class SettingsStore {
    private let storage: PrivateFileStorage
    private let lock = NSLock()
    private static let primary = "settings.json"
    private static let backup = "settings.backup.json"

    public init(directoryURL: URL) throws {
        storage = try PrivateFileStorage(directoryURL: directoryURL)
    }

    private func readFile(_ name: String) throws -> Data? {
        try storage.readFile(name, maximumBytes: SettingsSchema.maximumBytes)
    }

    private func atomicWrite(_ data: Data, name: String) throws {
        try storage.atomicWrite(data, name: name)
    }

    public func load() throws -> SettingsLoad {
        lock.lock()
        defer { lock.unlock() }
        return try loadUnlocked()
    }

    private func loadUnlocked() throws -> SettingsLoad {
        let primary: Data?
        var damaged = false
        do { primary = try readFile(Self.primary) }
        catch SettingsStoreError.tooLarge { primary = nil; damaged = true }
        if let primary {
            do {
                let decoded = try SettingsSchema.decode(primary)
                return .init(origin: decoded.migrated ? .migrated : .primary,
                    revision: decoded.settings.revision, preferences: decoded.settings.policy, needsRepair: false)
            } catch SettingsStoreError.corrupt { damaged = true }
        }
        // Unknown versions, unsafe ownership/links and I/O errors propagate.
        // Recovery is read-only and never automatically replaces primary.
        do {
            if let backup = try readFile(Self.backup) {
                let decoded = try SettingsSchema.decode(backup)
                return .init(origin: .backupRecovery, revision: decoded.settings.revision,
                             preferences: decoded.settings.policy, needsRepair: true)
            }
        } catch SettingsStoreError.corrupt { damaged = true }
          catch SettingsStoreError.tooLarge { damaged = true }
        return .init(origin: damaged ? .damaged : .defaults, revision: 0,
                     preferences: .defaults(), needsRepair: damaged)
    }

    // Compare-and-swap within this store instance only. A recovery result is
    // not a license to overwrite evidence; explicit repair belongs to P03-008.
    @discardableResult
    public func save(_ policy: PolicySettings, expectedRevision: Int) throws -> StoredSettings {
        lock.lock()
        defer { lock.unlock() }
        let loaded = try loadUnlocked()
        guard !loaded.needsRepair else { throw SettingsStoreError.recoveryRequired }
        guard expectedRevision == loaded.revision, expectedRevision < Int.max else {
            throw SettingsStoreError.revisionConflict
        }
        // Check existing backup security even when primary is valid. Never
        // replace an unsafe target silently.
        _ = try readFile(Self.backup)
        let previous = try readFile(Self.primary)
        let next = StoredSettings(revision: expectedRevision + 1, policy: policy)
        let encoded = try SettingsSchema.encode(next)
        if let previous { try atomicWrite(previous, name: Self.backup) }
        try atomicWrite(encoded, name: Self.primary)
        return next
    }
}
#endif

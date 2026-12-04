#if os(macOS)
import Foundation
import Darwin
import ChargeGuardCore

// Development-only, single owner / single writer. Caller supplies an existing
// private directory under trusted ancestors. No privileged path or IPC input.
// Directory descriptor pins the opened directory; final components never follow
// symlinks. Same-UID adversaries, ACLs and cross-process writers are not isolated.
public final class SettingsStore {
    private let directory: Int32
    private let lock = NSLock()
    private static let primary = "settings.json"
    private static let backup = "settings.backup.json"

    public init(directoryURL: URL) throws {
        guard directoryURL.isFileURL else { throw SettingsStoreError.unsafeDirectory }
        let fd = Darwin.open(directoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SettingsStoreError.unsafeDirectory }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              (info.st_mode & 0o7777) == 0o700 else {
            Darwin.close(fd)
            throw SettingsStoreError.unsafeDirectory
        }
        directory = fd
    }

    deinit { Darwin.close(directory) }

    private func readFile(_ name: String) throws -> Data? {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw SettingsStoreError.unsafeFile }
            throw SettingsStoreError.ioFailure
        }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw SettingsStoreError.ioFailure }
        guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_uid == geteuid(), (info.st_mode & 0o7777) == 0o600,
              info.st_nlink == 1 else { throw SettingsStoreError.unsafeFile }
        guard info.st_size >= 0, info.st_size <= SettingsSchema.maximumBytes else {
            throw SettingsStoreError.tooLarge
        }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw SettingsStoreError.ioFailure
            }
            if count == 0 { break }
            guard result.count + count <= SettingsSchema.maximumBytes else {
                throw SettingsStoreError.tooLarge
            }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }

    private func atomicWrite(_ data: Data, name: String) throws {
        let temporary = ".cg-" + UUID().uuidString + ".tmp"
        let fd = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw SettingsStoreError.ioFailure }
        var renamed = false
        defer {
            Darwin.close(fd)
            if !renamed { _ = unlinkat(directory, temporary, 0) }
        }
        guard fchmod(fd, mode_t(0o600)) == 0 else { throw SettingsStoreError.ioFailure }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                guard let base = bytes.baseAddress else { throw SettingsStoreError.ioFailure }
                let count = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw SettingsStoreError.ioFailure }
                offset += count
            }
        }
        guard fsync(fd) == 0 else { throw SettingsStoreError.ioFailure }
        guard renameat(directory, temporary, directory, name) == 0 else {
            throw SettingsStoreError.ioFailure
        }
        renamed = true
        // Rename already happened. Report uncertainty rather than falsely
        // claiming the previous version is still present.
        guard fsync(directory) == 0 else { throw SettingsStoreError.commitUncertain }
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

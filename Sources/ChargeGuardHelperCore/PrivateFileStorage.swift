#if os(macOS)
import Foundation
import Darwin
import ChargeGuardCore

// Development-only, single owner / single writer. Caller supplies an existing
// private directory under trusted ancestors. No privileged path or IPC input.
// Directory descriptor pins the opened directory; final components never follow
// symlinks. Same-UID adversaries, ACLs and cross-process writers are not isolated.
internal final class PrivateFileStorage {
    private let directory: Int32

    init(directoryURL: URL) throws {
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

    func readFile(_ name: String, maximumBytes: Int) throws -> Data? {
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
        guard info.st_size >= 0, info.st_size <= maximumBytes else {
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
            guard result.count + count <= maximumBytes else {
                throw SettingsStoreError.tooLarge
            }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }

    func atomicWrite(_ data: Data, name: String,
                     simulateDirectorySyncFailure: Bool = false) throws {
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
        // Internal fixture fault injection can only cause failure, never
        // bypass a required sync and report success. Default is real fsync.
        guard !simulateDirectorySyncFailure else { throw SettingsStoreError.commitUncertain }
        guard fsync(directory) == 0 else { throw SettingsStoreError.commitUncertain }
    }

}
#endif

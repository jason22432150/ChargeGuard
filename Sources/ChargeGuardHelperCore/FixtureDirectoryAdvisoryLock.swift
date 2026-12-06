#if os(macOS)
import Foundation
import Darwin

internal enum FixtureDirectoryLockError: Error, Equatable {
    case unsafeDirectory
    case unsafeFile
    case ownerBusy
    case ioFailure
}

// Development/mock-only advisory lock for cooperating fixture writers.
// This is not a root-owned production state directory or a security boundary
// against processes running as the same UID.
internal final class FixtureDirectoryAdvisoryLock {
    private let descriptor: Int32

    init(directoryURL: URL, filename: String) throws {
        guard directoryURL.isFileURL, Self.validFilename(filename) else {
            throw FixtureDirectoryLockError.unsafeDirectory
        }

        let directory = Darwin.open(directoryURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw FixtureDirectoryLockError.unsafeDirectory }
        defer { Darwin.close(directory) }

        var directoryInfo = stat()
        guard fstat(directory, &directoryInfo) == 0,
              directoryInfo.st_uid == geteuid(),
              (directoryInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              (directoryInfo.st_mode & 0o7777) == 0o700 else {
            throw FixtureDirectoryLockError.unsafeDirectory
        }

        var fd = openat(directory, filename,
            O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        let created = fd >= 0
        if fd < 0 && errno == EEXIST {
            fd = openat(directory, filename, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else {
            if errno == ELOOP { throw FixtureDirectoryLockError.unsafeFile }
            throw FixtureDirectoryLockError.ioFailure
        }

        if created && fchmod(fd, mode_t(0o600)) != 0 {
            Darwin.close(fd)
            throw FixtureDirectoryLockError.ioFailure
        }

        var fileInfo = stat()
        guard fstat(fd, &fileInfo) == 0,
              (fileInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              fileInfo.st_uid == geteuid(),
              (fileInfo.st_mode & 0o7777) == 0o600,
              fileInfo.st_nlink == 1 else {
            Darwin.close(fd)
            throw FixtureDirectoryLockError.unsafeFile
        }

        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let failure = errno
            Darwin.close(fd)
            if failure == EWOULDBLOCK || failure == EAGAIN {
                throw FixtureDirectoryLockError.ownerBusy
            }
            throw FixtureDirectoryLockError.ioFailure
        }
        descriptor = fd
    }

    var isHeld: Bool { descriptor >= 0 }

    deinit {
        _ = flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
    }

    private static func validFilename(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != "..", value.utf8.count <= 128 else {
            return false
        }
        return value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) ||
            (97...122).contains(byte) || [45, 46, 95].contains(byte)
        }
    }
}
#endif

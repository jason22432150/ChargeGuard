import Foundation
import XCTest
import Darwin
@testable import ChargeGuardHelperCore

#if os(macOS)
final class NativeTargetRestorationSessionTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private var host: NativeHostBinding {
        NativeHostBinding(model: "Mac14,10", architecture: .arm64, osVersion: "27.2.1",
            osBuild: "26B131", firmwareVersion: "11881.140.96.0.0")!
    }

    private var original: NativeLimitPreferenceState {
        NativeLimitPreferenceState(featureEnabled: true, targetPercent: 90)!
    }

    private var target: NativeLimitPreferenceState {
        NativeLimitPreferenceState(featureEnabled: true, targetPercent: 80)!
    }

    private func adapter(_ state: NativeLimitPreferenceState? = nil,
                         fault: MockNativeTargetFault = .none) -> MockNativeTargetAdapter {
        MockNativeTargetAdapter(host: host, initialState: state ?? original,
                                simulationAllowed: true, fault: fault)
    }

    private func makeSession(_ root: URL, _ adapter: MockNativeTargetAdapter,
                         simulation: Bool = true) throws -> NativeTargetRestorationSession {
        try NativeTargetRestorationSession(directoryURL: root, adapter: adapter,
                                           simulationAllowed: simulation)
    }

    private func apply(_ session: NativeTargetRestorationSession) throws {
        _ = try session.capture(host: host, now: 0)
        _ = try session.prepareRegistration(targetState: target, host: host, now: 1)
        _ = try session.registerPrepared(now: 2)
        _ = try session.confirmRegistration(now: 3)
    }

    func testProductionExecutionIsDeniedWithoutSimulationOptIn() throws {
        let adapter = self.adapter()
        let session = try makeSession(fixture(), adapter, simulation: false)
        XCTAssertThrowsError(try session.capture(host: host, now: 0)) {
            XCTAssertEqual($0 as? NativeTargetSessionError, .simulationRequired)
        }
        let status = session.status()
        XCTAssertTrue(status.simulationOnly)
        XCTAssertTrue(status.fixtureAdvisoryLockHeld)
        XCTAssertFalse(status.crossProcessOwnershipEnforced)
        XCTAssertFalse(status.productionAdapterAvailable)
        XCTAssertFalse(status.physicalMachineVerified)
        XCTAssertFalse(status.executionAuthorized)
    }

    func testIntegratedRegistrationIndependentReadbackAndExactRestore() throws {
        let root = try fixture()
        let adapter = self.adapter()
        do {
            let session = try makeSession(root, adapter)
            let snapshot = try session.capture(host: host, now: 0)
            XCTAssertEqual(session.status().record?.snapshotID, snapshot.id)
            XCTAssertEqual(session.status().record?.phase, .captured)
            XCTAssertTrue(session.status().fixtureAdvisoryLockHeld)

            _ = try session.prepareRegistration(targetState: target, host: host, now: 1)
            let registrationAck = try session.registerPrepared(now: 2)
            XCTAssertEqual(registrationAck.operation, .registerTarget)
            XCTAssertEqual(registrationAck.sequence, 1)
            XCTAssertEqual(session.status().record?.phase, .registrationAcknowledged)
            XCTAssertEqual(session.status().record?.acknowledgement?.sequence, 1)

            let applied = try session.confirmRegistration(now: 3)
            XCTAssertEqual(applied.phase, .applied)
            XCTAssertEqual(applied.lastReadbackSequence, registrationAck.sequence)
            _ = try session.observeCurrent(now: 4)

            _ = try session.prepareRestore(now: 5)
            let restoreAck = try session.restorePrepared(now: 6)
            XCTAssertEqual(restoreAck.operation, .restoreOriginalTarget)
            XCTAssertEqual(restoreAck.sequence, 2)
            let restored = try session.confirmRestore(now: 7)
            XCTAssertEqual(restored.phase, .restored)
            XCTAssertEqual(restored.lastReadbackSequence, restoreAck.sequence)
            XCTAssertFalse(session.status().reviewRequired)
        }

        let finalReadback = try adapter.readTarget(host: host, now: 8)
        XCTAssertEqual(finalReadback.preferenceState, original)
        XCTAssertEqual(finalReadback.registration, .registered)

        let reopened = try makeSession(root, self.adapter())
        XCTAssertFalse(reopened.status().reviewRequired)
        XCTAssertEqual(reopened.status().record?.phase, .restored)
        XCTAssertFalse(reopened.status().executionAuthorized)
    }

    func testOriginallyAbsentPreferenceKeysAreRestoredExactly() throws {
        let absent = NativeLimitPreferenceState(featureEnabled: nil, targetPercent: nil)!
        let adapter = self.adapter(absent)
        let session = try makeSession(fixture(), adapter)
        _ = try session.capture(host: host, now: 0)
        _ = try session.prepareRegistration(targetState: target, host: host, now: 1)
        _ = try session.registerPrepared(now: 2)
        _ = try session.confirmRegistration(now: 3)
        _ = try session.prepareRestore(now: 4)
        _ = try session.restorePrepared(now: 5)
        _ = try session.confirmRestore(now: 6)

        let restored = try adapter.readTarget(host: host, now: 7)
        XCTAssertNil(restored.preferenceState.featureEnabled)
        XCTAssertNil(restored.preferenceState.targetPercent)
        XCTAssertEqual(restored.registration, .notRegistered)
    }

    func testEveryUnfinishedCheckpointRequiresReviewAfterRestart() throws {
        for boundary in 0...5 {
            let root = try fixture()
            do {
                let adapter = self.adapter()
                let active = try makeSession(root, adapter)
                _ = try active.capture(host: host, now: 0)
                if boundary >= 1 {
                    _ = try active.prepareRegistration(targetState: target, host: host, now: 1)
                }
                if boundary >= 2 {
                    _ = try active.registerPrepared(now: 2)
                }
                if boundary >= 3 {
                    _ = try active.confirmRegistration(now: 3)
                }
                if boundary >= 4 {
                    _ = try active.prepareRestore(now: 4)
                }
                if boundary >= 5 {
                    _ = try active.restorePrepared(now: 5)
                }
            }

            let restarted = try makeSession(root, self.adapter())
            XCTAssertTrue(restarted.status().reviewRequired, "boundary \(boundary)")
            XCTAssertThrowsError(try restarted.capture(host: host, now: 10)) {
                XCTAssertEqual($0 as? NativeTargetSessionError, .reviewRequired)
            }
        }
    }

    func testExternalPreferenceChangeIsNeverOverwritten() throws {
        let adapter = self.adapter()
        let session = try makeSession(fixture(), adapter)
        _ = try session.capture(host: host, now: 0)
        let external = NativeLimitPreferenceState(featureEnabled: true, targetPercent: 85)!
        adapter.injectExternalStateForTesting(external, registration: .registered)

        XCTAssertThrowsError(try session.prepareRegistration(targetState: target, host: host, now: 1)) {
            XCTAssertEqual($0 as? NativeTargetSessionError, .reviewRequired)
        }
        XCTAssertEqual(session.status().record?.phase, .reviewRequired)
        XCTAssertEqual(session.status().record?.failure, .externalStateChanged)

        let readback = try adapter.readTarget(host: host, now: 2)
        XCTAssertEqual(readback.preferenceState, external)
    }

    func testUnknownRegistrationCannotBeCaptured() throws {
        let adapter = self.adapter()
        adapter.injectExternalStateForTesting(original, registration: .unknown)
        let session = try makeSession(fixture(), adapter)

        XCTAssertThrowsError(try session.capture(host: host, now: 0)) {
            XCTAssertEqual($0 as? NativeTargetSessionError, .registrationUnknown)
        }
        XCTAssertNil(session.status().record)
    }

    func testRegistrationReadbackMismatchRequiresManualReview() throws {
        let adapter = self.adapter(fault: .registrationReadbackMismatch)
        let session = try makeSession(fixture(), adapter)
        _ = try session.capture(host: host, now: 0)
        _ = try session.prepareRegistration(targetState: target, host: host, now: 1)
        _ = try session.registerPrepared(now: 2)

        XCTAssertThrowsError(try session.confirmRegistration(now: 3)) {
            XCTAssertEqual($0 as? NativeTargetSessionError, .reviewRequired)
        }
        XCTAssertTrue(session.status().reviewRequired)
        XCTAssertEqual(session.status().record?.phase, .reviewRequired)
        XCTAssertNotNil(session.status().record?.failure)
    }

    func testRestoreReadbackMismatchLatchesConflictAndNeverRetries() throws {
        let root = try fixture()
        let adapter = self.adapter(fault: .restoreReadbackMismatch)
        let session = try makeSession(root, adapter)
        try apply(session)
        _ = try session.prepareRestore(now: 4)
        _ = try session.restorePrepared(now: 5)

        XCTAssertThrowsError(try session.confirmRestore(now: 6)) {
            XCTAssertEqual($0 as? NativeTargetSessionError, .reviewRequired)
        }
        XCTAssertTrue(session.status().reviewRequired)

        let restoration = try NativeRestorationCoordinator(directoryURL: root, simulationAllowed: true)
        XCTAssertEqual(restoration.status().record?.phase, .conflict)
        XCTAssertEqual(restoration.status().record?.conflict, .restoreReadbackMismatch)
    }

    func testRejectedRegistrationIsNotRetriedOrAutomaticallyRestored() throws {
        let adapter = self.adapter(fault: .rejectRegistration)
        let session = try makeSession(fixture(), adapter)
        _ = try session.capture(host: host, now: 0)
        _ = try session.prepareRegistration(targetState: target, host: host, now: 1)

        XCTAssertThrowsError(try session.registerPrepared(now: 2)) {
            XCTAssertEqual($0 as? NativeTargetSessionError, .reviewRequired)
        }
        XCTAssertTrue(session.status().reviewRequired)
        let readback = try adapter.readTarget(host: host, now: 3)
        XCTAssertEqual(readback.preferenceState, original)
    }

    func testFixtureOwnershipLockRejectsSecondSessionUntilFirstReleases() throws {
        let root = try fixture()
        var first: NativeTargetRestorationSession? = try makeSession(root, self.adapter())
        XCTAssertTrue(first?.status().fixtureAdvisoryLockHeld == true)

        XCTAssertThrowsError(try makeSession(root, self.adapter())) {
            XCTAssertEqual($0 as? NativeTargetSessionError, .ownerBusy)
        }

        first = nil
        let second = try makeSession(root, self.adapter())
        XCTAssertTrue(second.status().fixtureAdvisoryLockHeld)
    }

    func testFixtureOwnershipLockBlocksIndependentProcess() throws {
        let root = try fixture()
        let session = try makeSession(root, self.adapter())
        let lockURL = root.appendingPathComponent(".native-target-session.lock")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", """
import errno
import fcntl
import os
import sys

fd = os.open(sys.argv[1], os.O_RDWR)
try:
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError as error:
    if error.errno not in (errno.EACCES, errno.EAGAIN):
        raise
    print("blocked")
else:
    print("acquired")
    sys.exit(2)
""", lockURL.path]

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()

        let output = String(decoding: outputPipe.fileHandleForReading.readDataToEndOfFile(),
                            as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let error = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(),
                           as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, error)
        XCTAssertEqual(output, "blocked")
        XCTAssertTrue(session.status().fixtureAdvisoryLockHeld)
    }

    func testOwnershipLockFileIsPrivateAndRejectsSymlinkAndHardlink() throws {
        let root = try fixture()
        let active = try makeSession(root, self.adapter())
        let lockURL = root.appendingPathComponent(".native-target-session.lock")
        var info = stat()
        XCTAssertEqual(lstat(lockURL.path, &info), 0)
        XCTAssertEqual(info.st_uid, geteuid())
        XCTAssertEqual(info.st_nlink, 1)
        XCTAssertEqual(info.st_mode & 0o7777, mode_t(0o600))
        XCTAssertTrue(active.status().fixtureAdvisoryLockHeld)

        let symlinkRoot = try fixture()
        let victim = symlinkRoot.appendingPathComponent("victim")
        try Data([1]).write(to: victim)
        try FileManager.default.createSymbolicLink(atPath:
            symlinkRoot.appendingPathComponent(".native-target-session.lock").path,
            withDestinationPath: victim.path)
        XCTAssertThrowsError(try makeSession(symlinkRoot, self.adapter())) {
            XCTAssertEqual($0 as? NativeTargetSessionError, .storageFailure)
        }

        let hardlinkRoot = try fixture()
        let source = hardlinkRoot.appendingPathComponent("source")
        try Data([2]).write(to: source)
        XCTAssertEqual(chmod(source.path, mode_t(0o600)), 0)
        try FileManager.default.linkItem(at: source,
            to: hardlinkRoot.appendingPathComponent(".native-target-session.lock"))
        XCTAssertThrowsError(try makeSession(hardlinkRoot, self.adapter())) {
            XCTAssertEqual($0 as? NativeTargetSessionError, .storageFailure)
        }
    }

    func testCorruptSessionCheckpointIsRejected() throws {
        let root = try fixture()
        do {
            let active = try makeSession(root, self.adapter())
            _ = try active.capture(host: host, now: 0)
        }
        let checkpoint = root.appendingPathComponent("native-target-session.json")
        let bytes = try Data(contentsOf: checkpoint)
        try Data(bytes.dropLast()).write(to: checkpoint)

        XCTAssertThrowsError(try makeSession(root, self.adapter())) {
            XCTAssertEqual($0 as? NativeTargetSessionError, .storageFailure)
        }
    }
}
#endif

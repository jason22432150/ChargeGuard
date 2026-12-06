import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHelperCore

#if os(macOS)
final class NativeRestorationCoordinatorTests: XCTestCase {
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
    private func coordinator(_ root: URL, simulation: Bool = true) throws -> NativeRestorationCoordinator {
        try NativeRestorationCoordinator(directoryURL: root, simulationAllowed: simulation)
    }

    func testRealExecutionIsDeniedWithoutSimulationOptIn() throws {
        let c = try coordinator(fixture(), simulation: false)
        XCTAssertThrowsError(try c.capture(host: host, originalState: original, now: 0)) {
            XCTAssertEqual($0 as? NativeRestorationError, .simulationRequired)
        }
        XCTAssertFalse(c.status().executionAuthorized)
        XCTAssertFalse(c.status().physicalMachineVerified)
        XCTAssertFalse(c.status().automaticRecoveryAvailable)
    }

    func testCaptureApplyObserveAndExactRestoreLifecycle() throws {
        let root = try fixture()
        let c = try coordinator(root)
        let snapshot = try c.capture(host: host, originalState: original, now: 0)
        XCTAssertEqual(c.status().record?.phase, .captured)
        _ = try c.prepareApply(snapshotID: snapshot.id, targetState: target,
            observedCurrentState: original, host: host, acquiredAt: 1, now: 1)
        let applied = try c.confirmApply(snapshotID: snapshot.id, observedState: target,
            host: host, acquiredAt: 2, now: 2)
        XCTAssertEqual(applied.phase, .applied)
        _ = try c.observeCurrent(snapshotID: snapshot.id, observedState: target,
            host: host, acquiredAt: 3, now: 3)
        _ = try c.prepareRestore(snapshotID: snapshot.id, observedCurrentState: target,
            host: host, acquiredAt: 4, now: 4)
        let restored = try c.confirmRestore(snapshotID: snapshot.id, observedState: original,
            host: host, acquiredAt: 5, now: 5)
        XCTAssertEqual(restored.phase, .restored)
        XCTAssertEqual(restored.expectedCurrentState, original)
        XCTAssertEqual(restored.desiredState, original)
        XCTAssertEqual(restored.snapshot.originalState, original)
        XCTAssertFalse(c.status().reviewRequired)
        let reopened = try coordinator(root)
        XCTAssertFalse(reopened.status().reviewRequired)
        XCTAssertEqual(reopened.status().record?.phase, .restored)
    }

    func testExternalChangeBeforeApplyLatchesConflict() throws {
        let c = try coordinator(fixture())
        let snapshot = try c.capture(host: host, originalState: original, now: 0)
        let changed = NativeLimitPreferenceState(featureEnabled: true, targetPercent: 85)!
        XCTAssertThrowsError(try c.prepareApply(snapshotID: snapshot.id, targetState: target,
            observedCurrentState: changed, host: host, acquiredAt: 1, now: 1)) {
            XCTAssertEqual($0 as? NativeRestorationError, .conflict)
        }
        XCTAssertEqual(c.status().record?.phase, .conflict)
        XCTAssertEqual(c.status().record?.conflict, .stateChangedBeforeApply)
        XCTAssertTrue(c.status().reviewRequired)
    }

    func testExternalChangeDuringControlPreventsAutomaticRestore() throws {
        let c = try coordinator(fixture())
        let snapshot = try c.capture(host: host, originalState: original, now: 0)
        _ = try c.prepareApply(snapshotID: snapshot.id, targetState: target,
            observedCurrentState: original, host: host, acquiredAt: 1, now: 1)
        _ = try c.confirmApply(snapshotID: snapshot.id, observedState: target,
            host: host, acquiredAt: 2, now: 2)
        let changed = NativeLimitPreferenceState(featureEnabled: true, targetPercent: 85)!
        XCTAssertThrowsError(try c.observeCurrent(snapshotID: snapshot.id, observedState: changed,
            host: host, acquiredAt: 3, now: 3))
        XCTAssertEqual(c.status().record?.conflict, .externalStateChanged)
        XCTAssertThrowsError(try c.prepareRestore(snapshotID: snapshot.id, observedCurrentState: changed,
            host: host, acquiredAt: 4, now: 4))
    }

    func testHostIdentityChangePreventsApply() throws {
        let c = try coordinator(fixture())
        let snapshot = try c.capture(host: host, originalState: original, now: 0)
        let changedHost = NativeHostBinding(model: "Mac14,9", architecture: .arm64,
            osVersion: "27.2.1", osBuild: "26B131", firmwareVersion: "11881.140.96.0.0")!
        XCTAssertThrowsError(try c.prepareApply(snapshotID: snapshot.id, targetState: target,
            observedCurrentState: original, host: changedHost, acquiredAt: 1, now: 1))
        XCTAssertEqual(c.status().record?.conflict, .hostIdentityChanged)
    }

    func testApplyAndRestoreReadbackMismatchLatchConflict() throws {
        do {
            let c = try coordinator(fixture())
            let snapshot = try c.capture(host: host, originalState: original, now: 0)
            _ = try c.prepareApply(snapshotID: snapshot.id, targetState: target,
                observedCurrentState: original, host: host, acquiredAt: 1, now: 1)
            XCTAssertThrowsError(try c.confirmApply(snapshotID: snapshot.id, observedState: original,
                host: host, acquiredAt: 2, now: 2))
            XCTAssertEqual(c.status().record?.conflict, .applyReadbackMismatch)
        }
        do {
            let c = try coordinator(fixture())
            let snapshot = try c.capture(host: host, originalState: original, now: 0)
            _ = try c.prepareApply(snapshotID: snapshot.id, targetState: target,
                observedCurrentState: original, host: host, acquiredAt: 1, now: 1)
            _ = try c.confirmApply(snapshotID: snapshot.id, observedState: target,
                host: host, acquiredAt: 2, now: 2)
            _ = try c.prepareRestore(snapshotID: snapshot.id, observedCurrentState: target,
                host: host, acquiredAt: 3, now: 3)
            XCTAssertThrowsError(try c.confirmRestore(snapshotID: snapshot.id, observedState: target,
                host: host, acquiredAt: 4, now: 4))
            XCTAssertEqual(c.status().record?.conflict, .restoreReadbackMismatch)
        }
    }

    func testUnfinishedSnapshotAfterRestartRequiresReviewAndNeverReplays() throws {
        for phase in [NativeRestorationPhase.captured, .applyPrepared, .applied, .restorePrepared] {
            let root = try fixture()
            let c = try coordinator(root)
            let snapshot = try c.capture(host: host, originalState: original, now: 0)
            if phase != .captured {
                _ = try c.prepareApply(snapshotID: snapshot.id, targetState: target,
                    observedCurrentState: original, host: host, acquiredAt: 1, now: 1)
            }
            if phase == .applied || phase == .restorePrepared {
                _ = try c.confirmApply(snapshotID: snapshot.id, observedState: target,
                    host: host, acquiredAt: 2, now: 2)
            }
            if phase == .restorePrepared {
                _ = try c.prepareRestore(snapshotID: snapshot.id, observedCurrentState: target,
                    host: host, acquiredAt: 3, now: 3)
            }
            let reopened = try coordinator(root)
            XCTAssertTrue(reopened.status().reviewRequired)
            XCTAssertEqual(reopened.status().record?.phase, phase)
            XCTAssertFalse(reopened.status().automaticRecoveryAvailable)
            XCTAssertThrowsError(try reopened.prepareRestore(snapshotID: snapshot.id,
                observedCurrentState: target, host: host, acquiredAt: 4, now: 4)) {
                XCTAssertEqual($0 as? NativeRestorationError, .reviewRequired)
            }
        }
    }

    func testStaleObservationAndInvalidClockFailClosed() throws {
        let c = try coordinator(fixture())
        let snapshot = try c.capture(host: host, originalState: original, now: 1)
        XCTAssertThrowsError(try c.prepareApply(snapshotID: snapshot.id, targetState: target,
            observedCurrentState: original, host: host, acquiredAt: 1, now: 2))
        XCTAssertEqual(c.status().record?.conflict, .staleObservation)

        let other = try coordinator(fixture())
        XCTAssertThrowsError(try other.capture(host: host, originalState: original, now: .nan))
        XCTAssertTrue(other.status().reviewRequired)
    }

    func testCorruptCheckpointAndUnsupportedVersionAreRejected() throws {
        let root = try fixture()
        let c = try coordinator(root)
        _ = try c.capture(host: host, originalState: original, now: 0)
        let url = root.appendingPathComponent("native-restoration.json")
        let originalBytes = try Data(contentsOf: url)
        try Data(originalBytes.dropLast()).write(to: url)
        XCTAssertThrowsError(try coordinator(root))
        try Data(#"{"schemaVersion":99}"#.utf8).write(to: url)
        XCTAssertThrowsError(try coordinator(root)) {
            XCTAssertEqual($0 as? NativeRestorationError, .unsupportedVersion)
        }
    }

    func testSnapshotContainsNoSerialOrUUIDIdentityFields() throws {
        let c = try coordinator(fixture())
        let snapshot = try c.capture(host: host, originalState: original, now: 0)
        let data = try JSONEncoder().encode(snapshot)
        let json = String(data: data, encoding: .utf8)!
        for forbidden in ["serial", "UUID", "serialNumber", "hardwareUUID", "platformUUID"] {
            XCTAssertFalse(json.localizedCaseInsensitiveContains(forbidden))
        }
        XCTAssertEqual(snapshot.host.model, "Mac14,10")
        XCTAssertEqual(snapshot.host.firmwareVersion, "11881.140.96.0.0")
    }

    func testInvalidPreferenceStateIsRejected() {
        XCTAssertNil(NativeLimitPreferenceState(featureEnabled: true, targetPercent: nil))
        XCTAssertNil(NativeLimitPreferenceState(featureEnabled: false, targetPercent: 101))
        XCTAssertNotNil(NativeLimitPreferenceState(featureEnabled: nil, targetPercent: nil))
        XCTAssertNil(NativeHostBinding(model: "Mac14,10", architecture: .unknown,
            osVersion: "27.2.1", osBuild: "26B131", firmwareVersion: "11881"))
    }
}
#endif

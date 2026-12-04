import Foundation
import XCTest
import ChargeGuardHelperCore
#if os(macOS)
final class OperationJournalTests: XCTestCase {
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func ack(_ record: JournalRecord, success: Bool = true) -> JournalAcknowledgement {
        .init(id: record.id, operation: record.operation, succeeded: success)
    }
    func readback(_ record: JournalRecord, at: Double = 2, charging: Bool = false,
                  forced: Bool = false) -> JournalReadback {
        .init(id: record.id, operation: record.operation, acquiredAt: at,
              adapterConnected: true, chargingPermitted: charging, forcedDischarge: forced)
    }
    func testDefaultDenied() throws {
        let j = try OperationJournal(directoryURL: fixture())
        XCTAssertThrowsError(try j.begin(.forceDischarge, now: 0)) {
            XCTAssertEqual($0 as? JournalError, .simulationRequired)
        }
        XCTAssertEqual(j.startup().status, .noRecord)
        XCTAssertFalse(j.startup().executionAuthorized)
        XCTAssertFalse(j.startup().replayAllowed)
    }
    func testPreparedAcknowledgedVerifiedAndNextOperation() throws {
        let j = try OperationJournal(directoryURL: fixture(), simulationAllowed: true)
        let first = try j.begin(.forceDischarge, now: 0)
        XCTAssertEqual(first.phase, .prepared)
        XCTAssertThrowsError(try j.begin(.restoreAdapter, now: 0))
        XCTAssertThrowsError(try j.verify(readback(first, at: 0), now: 0))
        XCTAssertEqual(try j.acknowledge(ack(first), now: 1).phase, .acknowledged)
        XCTAssertEqual(try j.verify(readback(first, forced: true), now: 2).phase, .verified)
        let next = try j.begin(.restoreAdapter, now: 3)
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertEqual(next.sessionID, first.sessionID)
    }
    func testReopenNeverReplaysEvenVerified() throws {
        for phase in [JournalPhase.prepared, .acknowledged, .verified] {
            let root = try fixture()
            let j = try OperationJournal(directoryURL: root, simulationAllowed: true)
            let first = try j.begin(.inhibitCharging, now: 0)
            if phase != .prepared { _ = try j.acknowledge(ack(first), now: 1) }
            if phase == .verified { _ = try j.verify(readback(first), now: 2) }
            let reopened = try OperationJournal(directoryURL: root, simulationAllowed: true)
            XCTAssertEqual(reopened.startup().record?.phase, phase)
            XCTAssertEqual(reopened.startup().status, .reviewRequired)
            XCTAssertFalse(reopened.startup().replayAllowed)
            XCTAssertThrowsError(try reopened.begin(.restoreAdapter, now: 3))
            XCTAssertThrowsError(try reopened.acknowledge(ack(first), now: 3))
        }
    }
    func testMismatchedIDAndStaleReadback() throws {
        let j = try OperationJournal(directoryURL: fixture(), simulationAllowed: true)
        let first = try j.begin(.restoreAdapter, now: 0)
        XCTAssertThrowsError(try j.acknowledge(.init(id: UUID(), operation: .restoreAdapter, succeeded: true), now: 1))
        _ = try j.acknowledge(ack(first), now: 1)
        XCTAssertThrowsError(try j.verify(readback(first, at: 1), now: 2))
        XCTAssertEqual(try j.verify(readback(first), now: 2).phase, .verified)
    }
    func testThermalConstraintAndMismatchLatch() throws {
        let j = try OperationJournal(directoryURL: fixture(), simulationAllowed: true)
        XCTAssertThrowsError(try j.begin(.allowCharging, inhibitCharging: true, now: 0))
        let r = try j.begin(.restoreAdapter, inhibitCharging: true, now: 0)
        _ = try j.acknowledge(ack(r), now: 1)
        let failed = try j.verify(readback(r, charging: true), now: 2)
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertEqual(failed.failure, .readbackMismatch)
        XCTAssertThrowsError(try j.begin(.restoreAdapter, now: 3))
    }
    func testTimeoutAndExplicitFailure() throws {
        for late in [false, true] {
            let j = try OperationJournal(directoryURL: fixture(), simulationAllowed: true)
            let r = try j.begin(.restoreAdapter, now: 0)
            let failed = try j.acknowledge(ack(r, success: late), now: late ? 5 : 1)
            XCTAssertEqual(failed.failure, late ? .acknowledgementTimeout : .executorFailed)
        }
        let j = try OperationJournal(directoryURL: fixture(), simulationAllowed: true)
        let r = try j.begin(.restoreAdapter, now: 0)
        _ = try j.acknowledge(ack(r), now: 1)
        XCTAssertEqual(try j.verify(readback(r), now: 11).failure, .observationTimeout)
    }
    func testCorruptionAndFutureSchemaRejected() throws {
        let root = try fixture()
        let j = try OperationJournal(directoryURL: root, simulationAllowed: true)
        _ = try j.begin(.forceDischarge, now: 0)
        let url = root.appendingPathComponent("operation-journal.json")
        let original = try String(contentsOf: url, encoding: .utf8)
        try Data(original.replacingOccurrences(of: "forceDischarge", with: "restoreAdapter").utf8).write(to: url)
        XCTAssertThrowsError(try OperationJournal(directoryURL: root, simulationAllowed: true))
        try Data(#"{"schemaVersion":99}"#.utf8).write(to: url)
        XCTAssertThrowsError(try OperationJournal(directoryURL: root, simulationAllowed: true)) {
            XCTAssertEqual($0 as? JournalError, .unsupportedVersion)
        }
    }
    func testExternalDeletionAndClockFaultFailClosed() throws {
        let root = try fixture()
        let j = try OperationJournal(directoryURL: root, simulationAllowed: true)
        let r = try j.begin(.forceDischarge, now: 1)
        try FileManager.default.removeItem(at: root.appendingPathComponent("operation-journal.json"))
        XCTAssertThrowsError(try j.acknowledge(ack(r), now: 2))
        XCTAssertThrowsError(try j.begin(.restoreAdapter, now: 3))
        let other = try OperationJournal(directoryURL: fixture(), simulationAllowed: true)
        let p = try other.begin(.forceDischarge, now: 10)
        XCTAssertThrowsError(try other.acknowledge(ack(p), now: 9))
        XCTAssertThrowsError(try other.acknowledge(ack(p), now: 11))
    }
    func testJournalPermissionsAndIsolationFromSettings() throws {
        let root = try fixture()
        let settings = try SettingsStore(directoryURL: root)
        try settings.save(.defaults(), expectedRevision: 0)
        let j = try OperationJournal(directoryURL: root, simulationAllowed: true)
        _ = try j.begin(.restoreAdapter, now: 0)
        let file = root.appendingPathComponent("operation-journal.json")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try settings.load().revision, 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertThrowsError(try OperationJournal(directoryURL: root, simulationAllowed: true))
    }
}
#endif

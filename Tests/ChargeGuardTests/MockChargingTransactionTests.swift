import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHardware
import ChargeGuardHelperCore

#if os(macOS)
final class MockChargingTransactionTests: XCTestCase {
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func snapshot(_ soc: Double = 85, source: ReadingSource = .mock,
                  connection: AdapterConnection = .connected) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: .present,
              powerSource: .adapter, chargePercent: soc, isCharging: false, adapterConnection: connection)
    }
    var settings: PolicySettings {
        .init(enabled: true, limits: PolicySettings.defaults().limits)
    }
    func make(_ root: URL, soc: Double = 85, fault: MockHardwareFault = .none) throws -> MockChargingTransaction {
        try .init(directoryURL: root, snapshot: snapshot(soc), now: 0, simulationAllowed: true, fault: fault)
    }
    func checkpoint(_ root: URL) throws -> JournalRecord? {
        try OperationJournal(directoryURL: root).startup().record
    }
    func testUpperAndLowerThresholdsUseSameJournalIdentity() throws {
        for (soc, expected) in [(85.0, JournalOperation.inhibitCharging), (25.0, .allowCharging)] {
            let root = try fixture()
            let tx = try make(root, soc: soc)
            let ack = try tx.start(settings: settings, now: 0)
            XCTAssertEqual(ack.phase, .awaitingReadback)
            XCTAssertEqual(ack.record?.operation, expected)
            XCTAssertEqual(ack.record?.phase, .acknowledged)
            XCTAssertEqual(try checkpoint(root), ack.record)
            XCTAssertFalse(ack.executionAuthorized)
            let done = try tx.verify(now: 1)
            XCTAssertEqual(done.phase, .verified)
            XCTAssertEqual(done.record?.id, ack.record?.id)
            XCTAssertEqual(done.record?.phase, .verified)
            XCTAssertEqual(try checkpoint(root), done.record)
            XCTAssertNil(done.runtime.pendingOperation)
            XCTAssertThrowsError(try tx.start(settings: settings, now: 2))
        }
    }
    func testDisabledPolicyDoesNotDispatch() throws {
        let root = try fixture()
        let tx = try make(root)
        XCTAssertEqual(try tx.start(settings: .defaults(), now: 0).phase, .noOperation)
        XCTAssertNil(try checkpoint(root))
        XCTAssertThrowsError(try tx.verify(now: 1))
    }
    func testDefaultAndRealSourceRejected() throws {
        let root = try fixture()
        XCTAssertThrowsError(try MockChargingTransaction(directoryURL: root, snapshot: snapshot(), now: 0))
        XCTAssertThrowsError(try MockChargingTransaction(directoryURL: root, snapshot: snapshot(source: .ioPowerSources),
                                                        now: 0, simulationAllowed: true))
        XCTAssertNil(try checkpoint(root))
    }
    func testDischargePolicyRejectedBeforeJournal() throws {
        let root = try fixture()
        let tx = try make(root)
        let discharge = PolicySettings(enabled: true, limits: settings.limits, aboveLimitMode: .discharge)
        XCTAssertThrowsError(try tx.start(settings: discharge, now: 0)) {
            XCTAssertEqual($0 as? ChargingTransactionError, .unsupportedPolicy)
        }
        XCTAssertEqual(tx.status().phase, .ready)
        XCTAssertNil(try checkpoint(root))
    }
    func testFalseAckCannotVerify() throws {
        let root = try fixture()
        let tx = try make(root, fault: .acknowledgeWithoutApplying)
        _ = try tx.start(settings: settings, now: 0)
        XCTAssertThrowsError(try tx.verify(now: 1))
        XCTAssertEqual(tx.status().phase, .reviewRequired)
        XCTAssertTrue(tx.status().runtime.reviewRequired)
        XCTAssertEqual(try checkpoint(root)?.phase, .acknowledged)
        XCTAssertThrowsError(try tx.verify(now: 2))
    }
    func testLostAckPreservesPreparedAndRestartDenied() throws {
        let root = try fixture()
        let tx = try make(root, fault: .loseAcknowledgementAfterApply)
        XCTAssertThrowsError(try tx.start(settings: settings, now: 0))
        XCTAssertEqual(tx.status().phase, .reviewRequired)
        XCTAssertEqual(try checkpoint(root)?.phase, .prepared)
        XCTAssertThrowsError(try make(root))
    }
    func testExplicitRejectedAckPersistsFailure() throws {
        let root = try fixture()
        let tx = try make(root, fault: .rejectBeforeApply)
        XCTAssertThrowsError(try tx.start(settings: settings, now: 0))
        XCTAssertEqual(tx.status().phase, .reviewRequired)
        XCTAssertEqual(try checkpoint(root)?.phase, .failed)
        XCTAssertEqual(try checkpoint(root)?.failure, .executorFailed)
    }
    func testUnavailableStaleAndTimeoutReadbackLock() throws {
        for (fault, time) in [(MockHardwareFault.readbackUnavailable, 1.0), (.none, 0), (.none, 10)] {
            let root = try fixture()
            let tx = try make(root, fault: fault)
            _ = try tx.start(settings: settings, now: 0)
            XCTAssertThrowsError(try tx.verify(now: time))
            XCTAssertEqual(tx.status().phase, .reviewRequired)
            XCTAssertEqual(try checkpoint(root)?.phase, .acknowledged)
            XCTAssertThrowsError(try make(root))
        }
    }
    func testPreflightReadbackFailureNeverCreatesCheckpoint() throws {
        let root = try fixture()
        let tx = try make(root, fault: .initialReadbackUnavailable)
        XCTAssertThrowsError(try tx.start(settings: settings, now: 0)) {
            XCTAssertEqual($0 as? HardwareError, .readbackUnavailable)
        }
        XCTAssertEqual(tx.status().phase, .reviewRequired)
        XCTAssertTrue(tx.status().runtime.reviewRequired)
        XCTAssertNil(try checkpoint(root))
        XCTAssertThrowsError(try tx.start(settings: settings, now: 1))
    }
    func testExternalCheckpointChangeBlocksVerification() throws {
        let root = try fixture()
        let tx = try make(root)
        _ = try tx.start(settings: settings, now: 0)
        try FileManager.default.removeItem(at: root.appendingPathComponent("operation-journal.json"))
        XCTAssertThrowsError(try tx.verify(now: 1))
        XCTAssertTrue(tx.status().runtime.reviewRequired)
        XCTAssertEqual(tx.status().phase, .reviewRequired)
    }
}
#endif

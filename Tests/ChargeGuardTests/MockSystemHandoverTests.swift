import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHardware
import ChargeGuardHelperCore

#if os(macOS)
final class MockSystemHandoverTests: XCTestCase {
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func snapshot(_ soc: Double = 95) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: .mock, presence: .present,
              powerSource: .adapter, chargePercent: soc, isCharging: false, adapterConnection: .connected)
    }
    func charging(_ root: URL, fault: MockHardwareFault = .none) throws -> MockChargingTransaction {
        let tx = try MockChargingTransaction(directoryURL: root, snapshot: snapshot(), now: 0,
                                            simulationAllowed: true, handoverFault: fault)
        _ = try tx.start(settings: .init(enabled: true, limits: PolicySettings.defaults().limits), now: 0)
        _ = try tx.verify(now: 1)
        return tx
    }
    func cycle(_ root: URL, thermal: Bool = false) throws -> MockDischargeCycle {
        try .init(directoryURL: root, snapshot: snapshot(), settings: .init(enabled: true,
            limits: PolicySettings.defaults().limits, aboveLimitMode: .discharge,
            thermal: .init(enabled: thermal)), now: 0, simulationAllowed: true)
    }
    func testChargingHandoverRequiresVerifiedReadbackBeforeRelease() throws {
        let root = try fixture()
        let tx = try charging(root)
        let previous = tx.status().record
        let ack = try tx.beginSystemHandover(now: 2)
        XCTAssertEqual(ack.phase, .awaitingReadback)
        XCTAssertEqual(ack.record.operation, .restoreSystem)
        XCTAssertNotEqual(ack.record.id, previous?.id)
        XCTAssertEqual(ack.runtime.ownership.status, .owned)
        XCTAssertEqual(ack.record.phase, .acknowledged)
        let done = try tx.verifySystemHandover(now: 3)
        XCTAssertEqual(done.phase, .released)
        XCTAssertEqual(done.record.id, ack.record.id)
        XCTAssertEqual(done.record.phase, .verified)
        XCTAssertEqual(done.runtime.ownership.reason, .released)
        XCTAssertEqual(done.runtime.ownership.status, .reviewRequired)
        XCTAssertTrue(done.runtime.reviewRequired)
        XCTAssertFalse(done.executionAuthorized)
        XCTAssertEqual(try OperationJournal(directoryURL: root).startup().record, done.record)
        XCTAssertThrowsError(try tx.beginSystemHandover(now: 4))
        XCTAssertThrowsError(try charging(root))
    }
    func testDischargeMustRestoreAdapterBeforeHandover() throws {
        let root = try fixture()
        let c = try cycle(root)
        _ = try c.start(now: 0)
        _ = try c.verify(now: 1)
        XCTAssertThrowsError(try c.beginSystemHandover(now: 2))
        _ = try c.advance(chargePercent: 80, now: 2)
        XCTAssertThrowsError(try c.beginSystemHandover(now: 2))
        _ = try c.verify(now: 3)
        let ack = try c.beginSystemHandover(now: 4)
        XCTAssertEqual(ack.record.operation, .restoreSystem)
        XCTAssertEqual(try c.verifySystemHandover(now: 5).phase, .released)
        XCTAssertEqual(c.status().phase, .systemReleased)
    }
    func testThermalPolicyCannotBeBypassedByHandover() throws {
        let c = try cycle(fixture(), thermal: true)
        _ = try c.start(temperatureCelsius: 32, now: 0)
        _ = try c.verify(now: 1)
        _ = try c.advance(chargePercent: 90, temperatureCelsius: 42, now: 2)
        _ = try c.verify(now: 3)
        XCTAssertThrowsError(try c.beginSystemHandover(now: 4))
        XCTAssertEqual(c.status().record?.operation, .restoreAdapter)
        XCTAssertEqual(c.status().record?.inhibitCharging, true)
    }
    func testLostAndRejectedHandoverAcknowledgementNeverRelease() throws {
        for (fault, phase) in [(MockHardwareFault.loseAcknowledgementAfterApply, JournalPhase.prepared),
                               (.rejectBeforeApply, .failed)] {
            let root = try fixture()
            let tx = try charging(root, fault: fault)
            XCTAssertThrowsError(try tx.beginSystemHandover(now: 2))
            XCTAssertEqual(tx.status().phase, .reviewRequired)
            XCTAssertNotEqual(tx.status().runtime.ownership.reason, .released)
            let saved = try OperationJournal(directoryURL: root).startup().record
            XCTAssertEqual(saved?.operation, .restoreSystem)
            XCTAssertEqual(saved?.phase, phase)
        }
    }
    func testFalseAckUnavailableAndTimeoutDoNotRelease() throws {
        for (fault, time) in [(MockHardwareFault.acknowledgeWithoutApplying, 3.0),
                              (.readbackUnavailable, 3), (.none, 2), (.none, 12)] {
            let root = try fixture()
            let tx = try charging(root, fault: fault)
            _ = try tx.beginSystemHandover(now: 2)
            XCTAssertThrowsError(try tx.verifySystemHandover(now: time))
            XCTAssertEqual(tx.status().phase, .reviewRequired)
            XCTAssertNotEqual(tx.status().runtime.ownership.reason, .released)
            XCTAssertEqual(try OperationJournal(directoryURL: root).startup().record?.phase, .acknowledged)
        }
    }
    func testJournalRequiresExplicitSystemManagedEvidence() throws {
        let root = try fixture()
        let journal = try OperationJournal(directoryURL: root, simulationAllowed: true)
        XCTAssertThrowsError(try journal.begin(.restoreSystem, inhibitCharging: true, now: 0))
        let r = try journal.begin(.restoreSystem, now: 0)
        _ = try journal.acknowledge(.init(id: r.id, operation: .restoreSystem, succeeded: true), now: 1)
        let result = try journal.verify(.init(id: r.id, operation: .restoreSystem, acquiredAt: 2,
            adapterConnected: true, chargingPermitted: false, forcedDischarge: false), now: 2)
        XCTAssertEqual(result.phase, .failed)
        XCTAssertEqual(result.failure, .readbackMismatch)
    }
    func testCheckpointDeletionBeforeHandoverReadbackBlocksRelease() throws {
        let root = try fixture()
        let tx = try charging(root)
        _ = try tx.beginSystemHandover(now: 2)
        try FileManager.default.removeItem(at: root.appendingPathComponent("operation-journal.json"))
        XCTAssertThrowsError(try tx.verifySystemHandover(now: 3))
        XCTAssertNotEqual(tx.status().runtime.ownership.reason, .released)
        XCTAssertEqual(tx.status().phase, .reviewRequired)
    }
}
#endif

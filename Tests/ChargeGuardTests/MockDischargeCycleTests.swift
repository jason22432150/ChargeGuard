import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHardware
import ChargeGuardHelperCore

#if os(macOS)
final class MockDischargeCycleTests: XCTestCase {
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func snapshot(_ soc: Double = 95, source: ReadingSource = .mock) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: .present,
              powerSource: .adapter, chargePercent: soc, isCharging: false, adapterConnection: .connected)
    }
    func settings(upper: Int = 80, lower: Int = 25, thermal: Bool = false) throws -> PolicySettings {
        try .init(enabled: true, limits: .init(lower: lower, upper: upper), aboveLimitMode: .discharge,
                  thermal: .init(enabled: thermal))
    }
    func make(_ root: URL, soc: Double = 95, settings: PolicySettings? = nil,
              fault: MockHardwareFault = .none) throws -> MockDischargeCycle {
        try .init(directoryURL: root, snapshot: snapshot(soc), settings: settings ?? self.settings(),
                  now: 0, simulationAllowed: true, fault: fault)
    }
    func testTargetCycleUsesNewJournalIDsAndVerifiedRestoration() throws {
        let root = try fixture()
        let c = try make(root)
        let start = try c.start(now: 0)
        XCTAssertEqual(start.record?.operation, .forceDischarge)
        XCTAssertEqual(start.phase, .awaitingReadback)
        let forced = try c.verify(now: 1)
        XCTAssertEqual(forced.phase, .discharging)
        XCTAssertEqual(forced.snapshot?.powerSource, .battery)
        let continued = try c.advance(chargePercent: 90, now: 2)
        XCTAssertEqual(continued.record?.operation, .forceDischarge)
        XCTAssertNotEqual(continued.record?.id, forced.record?.id)
        XCTAssertEqual(try c.verify(now: 3).phase, .discharging)
        let restore = try c.advance(chargePercent: 80, now: 4)
        XCTAssertEqual(restore.record?.operation, .restoreAdapter)
        XCTAssertEqual(restore.policyReason, .dischargeTargetReached)
        let done = try c.verify(now: 5)
        XCTAssertEqual(done.phase, .restored)
        XCTAssertEqual(done.snapshot?.powerSource, .adapter)
        XCTAssertEqual(done.snapshot?.chargePercent, 80)
        XCTAssertEqual(done.record?.phase, .verified)
        XCTAssertEqual(try OperationJournal(directoryURL: root).startup().record, done.record)
        XCTAssertFalse(done.executionAuthorized)
        XCTAssertThrowsError(try c.advance(chargePercent: 79, now: 6))
        XCTAssertThrowsError(try make(root))
    }
    func testLowBatteryInterruptsAboveConfiguredTarget() throws {
        let c = try make(fixture(), soc: 25, settings: settings(upper: 15, lower: 10))
        _ = try c.start(now: 0)
        _ = try c.verify(now: 1)
        let restore = try c.advance(chargePercent: 20, now: 2)
        XCTAssertEqual(restore.record?.operation, .restoreAdapter)
        XCTAssertEqual(restore.policyReason, .lowBatteryDischargeInterrupted)
        XCTAssertEqual(try c.verify(now: 3).phase, .restored)
    }
    func testThermalInterruptionRetainsChargingInhibition() throws {
        let c = try make(fixture(), settings: settings(thermal: true))
        _ = try c.start(temperatureCelsius: 32, now: 0)
        _ = try c.verify(now: 1)
        let restore = try c.advance(chargePercent: 90, temperatureCelsius: 41, now: 2)
        XCTAssertEqual(restore.record?.operation, .restoreAdapter)
        XCTAssertEqual(restore.record?.inhibitCharging, true)
        XCTAssertEqual(restore.policyReason, .thermalDischargeInterrupted)
        let result = try c.verify(now: 3)
        XCTAssertEqual(result.phase, .restored)
        XCTAssertEqual(result.snapshot?.isCharging, false)
    }
    func testMissingTemperatureRequiresConstrainedRestoration() throws {
        let c = try make(fixture(), settings: settings(thermal: true))
        _ = try c.start(temperatureCelsius: 32, now: 0)
        _ = try c.verify(now: 1)
        let restore = try c.advance(chargePercent: 90, now: 2)
        XCTAssertEqual(restore.record?.operation, .restoreAdapter)
        XCTAssertEqual(restore.record?.inhibitCharging, true)
        XCTAssertEqual(try c.verify(now: 3).phase, .restored)
    }
    func testLowAndHotStartNeverForceDischarge() throws {
        let low = try make(fixture(), soc: 20, settings: settings(upper: 15, lower: 10))
        XCTAssertEqual(try low.start(now: 0).record?.operation, .inhibitCharging)
        XCTAssertEqual(try low.verify(now: 1).phase, .noDischarge)
        let hot = try make(fixture(), settings: settings(thermal: true))
        XCTAssertEqual(try hot.start(temperatureCelsius: 42, now: 0).record?.operation, .inhibitCharging)
        XCTAssertEqual(try hot.verify(now: 1).phase, .noDischarge)
    }
    func testFailedForceReadbackNeverAdvancesSOC() throws {
        for fault in [MockHardwareFault.acknowledgeWithoutApplying, .readbackUnavailable] {
            let c = try make(fixture(), fault: fault)
            _ = try c.start(now: 0)
            XCTAssertThrowsError(try c.advance(chargePercent: 90, now: 0))
            XCTAssertThrowsError(try c.verify(now: 1))
            XCTAssertEqual(c.status().phase, .reviewRequired)
            XCTAssertThrowsError(try c.advance(chargePercent: 90, now: 2))
        }
    }
    func testRestoreTimeoutPreservesUncertainCheckpoint() throws {
        let root = try fixture()
        let c = try make(root)
        _ = try c.start(now: 0)
        _ = try c.verify(now: 1)
        let restore = try c.advance(chargePercent: 80, now: 2)
        XCTAssertThrowsError(try c.verify(now: 12))
        XCTAssertEqual(c.status().phase, .reviewRequired)
        let saved = try OperationJournal(directoryURL: root).startup().record
        XCTAssertEqual(saved?.id, restore.record?.id)
        XCTAssertEqual(saved?.phase, .acknowledged)
    }
    func testInvalidSOCAndExpiredOwnerFailClosed() throws {
        for (soc, time) in [(96.0, 2.0), (Double.nan, 2.0), (90, 15)] {
            let c = try make(fixture())
            _ = try c.start(now: 0)
            _ = try c.verify(now: 1)
            XCTAssertThrowsError(try c.advance(chargePercent: soc, now: time))
            XCTAssertEqual(c.status().phase, .reviewRequired)
        }
    }
    func testMockOptInAndForeignSourceDenied() throws {
        let root = try fixture()
        XCTAssertThrowsError(try MockDischargeCycle(directoryURL: root, snapshot: snapshot(),
                                                   settings: settings(), now: 0))
        XCTAssertThrowsError(try MockDischargeCycle(directoryURL: root, snapshot: snapshot(source: .ioPowerSources),
                                                   settings: settings(), now: 0, simulationAllowed: true))
        XCTAssertNil(try OperationJournal(directoryURL: root).startup().record)
    }
}
#endif

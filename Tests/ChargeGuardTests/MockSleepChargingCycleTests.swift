import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHardware
import ChargeGuardHelperCore

#if os(macOS)
final class MockSleepChargingCycleTests: XCTestCase {
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func make(_ root: URL, soc: Double = 60, mode: SleepChargingMode = .maintain,
              discharge: Bool = false, thermal: Bool = false, enabled: Bool = true,
              source: ReadingSource = .mock, simulationAllowed: Bool = true,
              fault: MockHardwareFault = .none) throws -> MockSleepChargingCycle {
        let snapshot = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: 0), source: source,
            presence: .present, powerSource: .adapter, chargePercent: soc,
            isCharging: true, adapterConnection: .connected)
        let settings = PolicySettings(enabled: enabled, limits: PolicySettings.defaults().limits,
            aboveLimitMode: discharge ? .discharge : .maintain, sleepChargingMode: mode,
            thermal: try .init(enabled: thermal))
        return try .init(directoryURL: root, snapshot: snapshot, settings: settings,
            now: 0, simulationAllowed: simulationAllowed, fault: fault)
    }
    func saved(_ root: URL) throws -> JournalRecord? {
        try OperationJournal(directoryURL: root).startup().record
    }
    func testMaintainNoOperationDuringSleepAndNewWakeEpoch() throws {
        let root = try fixture()
        let c = try make(root)
        let prepared = try c.prepare(now: 0)
        XCTAssertEqual(prepared.phase, .prepared)
        XCTAssertEqual(prepared.trace?.sleepReason, .sleepMaintain)
        XCTAssertNil(try saved(root))
        let asleep = try c.didSleep(now: 1)
        XCTAssertEqual(asleep.phase, .asleep)
        XCTAssertNil(asleep.snapshot)
        XCTAssertThrowsError(try c.evaluateAwake(now: 2))
        XCTAssertThrowsError(try c.evaluateAfterWake(now: 2))
        let wake = try c.didWake(now: 3)
        XCTAssertEqual(wake.phase, .awaitingWakeSample)
        XCTAssertEqual(wake.generation, 1)
        XCTAssertNil(wake.snapshot)
        XCTAssertNil(try saved(root))
        let ack = try c.evaluateAfterWake(now: 4)
        XCTAssertEqual(ack.record?.operation, .allowCharging)
        XCTAssertEqual(try c.verify(now: 5).phase, .completed)
    }
    func testStopModeVerifiedBeforeSleepAndOrdinaryWakePolicy() throws {
        let root = try fixture()
        let c = try make(root, soc: 10, mode: .inhibitCharging)
        let low = try c.prepare(now: 0)
        XCTAssertEqual(low.trace?.sleepReason, .sleepCriticalBattery)
        XCTAssertEqual(low.record?.operation, .allowCharging)
        XCTAssertEqual(try c.verify(now: 1).phase, .prepared)
        let normal = try make(fixture(), soc: 60, mode: .inhibitCharging)
        let ack = try normal.prepare(now: 0)
        XCTAssertEqual(ack.record?.operation, .inhibitCharging)
        XCTAssertEqual(try normal.verify(now: 1).snapshot?.isCharging, false)
        _ = try normal.didSleep(now: 2)
        _ = try normal.didWake(now: 3)
        XCTAssertEqual(try normal.evaluateAfterWake(now: 4).record?.operation, .inhibitCharging)
        XCTAssertEqual(try normal.verify(now: 5).phase, .completed)
    }
    func testThermalOverridesCriticalAndOldTemperatureCannotClearHold() throws {
        let c = try make(fixture(), soc: 10, mode: .inhibitCharging, thermal: true)
        let ack = try c.prepare(temperature: .init(celsius: 40, acquiredAt: 0), now: 0)
        XCTAssertEqual(ack.trace?.sleepReason, .sleepThermalProtection)
        XCTAssertEqual(ack.record?.operation, .inhibitCharging)
        _ = try c.verify(now: 1)
        _ = try c.didSleep(now: 2)
        _ = try c.didWake(now: 3)
        let wake = try c.evaluateAfterWake(temperature: .init(celsius: 32, acquiredAt: 1), now: 4)
        XCTAssertEqual(wake.record?.operation, .inhibitCharging)
        XCTAssertEqual(wake.record?.inhibitCharging, true)
        XCTAssertEqual(try c.verify(now: 5).phase, .completed)
    }
    func testUpperLimitNeverStartsDischargeDuringPrepare() throws {
        let c = try make(fixture(), soc: 95, discharge: true)
        let ack = try c.prepare(now: 0)
        XCTAssertEqual(ack.trace?.sleepReason, .sleepUpperLimit)
        XCTAssertEqual(ack.record?.operation, .inhibitCharging)
        XCTAssertEqual(try c.verify(now: 1).phase, .prepared)
    }
    func testVerifiedForceRestoresAdapterBeforeSleepWithThermalConstraint() throws {
        let root = try fixture()
        let c = try make(root, soc: 95, discharge: true, thermal: true)
        XCTAssertEqual(try c.evaluateAwake(temperature: .init(celsius: 32, acquiredAt: 0), now: 0).record?.operation, .forceDischarge)
        let forced = try c.verify(now: 1)
        XCTAssertEqual(forced.snapshot?.powerSource, .battery)
        let ack = try c.prepare(temperature: .init(celsius: 41, acquiredAt: 2), now: 2)
        XCTAssertEqual(ack.record?.operation, .restoreAdapter)
        XCTAssertEqual(ack.record?.inhibitCharging, true)
        XCTAssertNotEqual(ack.record?.id, forced.record?.id)
        let restored = try c.verify(now: 3)
        XCTAssertEqual(restored.phase, .prepared)
        XCTAssertEqual(restored.sleepPhase, .preparing)
        XCTAssertEqual(restored.snapshot?.powerSource, .adapter)
        XCTAssertEqual(restored.snapshot?.isCharging, false)
        XCTAssertEqual(restored.record?.phase, .verified)
        _ = try c.didSleep(now: 4)
        _ = try c.didWake(now: 5)
        let wake = try c.evaluateAfterWake(temperature: .init(celsius: 35, acquiredAt: 6), now: 6)
        XCTAssertEqual(wake.record?.operation, .inhibitCharging)
        XCTAssertEqual(try c.verify(now: 7).phase, .completed)
        XCTAssertFalse(c.status().executionAuthorized)
    }
    func testSleepBeforeVerificationLocksAndRetainsPendingRecord() throws {
        let root = try fixture()
        let c = try make(root, mode: .inhibitCharging)
        let ack = try c.prepare(now: 0)
        XCTAssertThrowsError(try c.didSleep(now: 1))
        XCTAssertEqual(c.status().phase, .reviewRequired)
        XCTAssertEqual(try saved(root), ack.record)
        XCTAssertThrowsError(try c.didWake(now: 2))
        XCTAssertThrowsError(try c.verify(now: 2))
    }
    func testExpiryAndFalseAcknowledgementFailClosed() throws {
        let root = try fixture()
        let c = try make(root, mode: .inhibitCharging)
        _ = try c.prepare(now: 0)
        let verified = try c.verify(now: 1)
        _ = try c.didSleep(now: 2)
        XCTAssertThrowsError(try c.didWake(now: 15))
        XCTAssertEqual(c.status().phase, .reviewRequired)
        XCTAssertEqual(try saved(root), verified.record)
        let other = try fixture()
        let failed = try make(other, mode: .inhibitCharging, fault: .acknowledgeWithoutApplying)
        _ = try failed.prepare(now: 0)
        XCTAssertThrowsError(try failed.verify(now: 1))
        XCTAssertEqual(failed.status().phase, .reviewRequired)
        XCTAssertEqual(try saved(other)?.phase, .acknowledged)
    }
    func testDisabledAndForeignSourceOrMissingOptIn() throws {
        let root = try fixture()
        XCTAssertThrowsError(try make(root, source: .ioPowerSources))
        XCTAssertThrowsError(try make(root, simulationAllowed: false))
        let c = try make(root, mode: .inhibitCharging, enabled: false)
        XCTAssertEqual(try c.prepare(now: 0).phase, .prepared)
        _ = try c.didSleep(now: 1)
        _ = try c.didWake(now: 2)
        XCTAssertEqual(try c.evaluateAfterWake(now: 3).phase, .completed)
        XCTAssertNil(try saved(root))
    }
}
#endif

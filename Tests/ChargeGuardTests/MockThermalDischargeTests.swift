import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHardware
import ChargeGuardHelperCore

#if os(macOS)
final class MockThermalDischargeTests: XCTestCase {
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func snapshot(source: ReadingSource = .mock) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: .present,
              powerSource: .adapter, chargePercent: 95, isCharging: false, adapterConnection: .connected)
    }
    func settings() throws -> PolicySettings {
        .init(enabled: true, limits: PolicySettings.defaults().limits, aboveLimitMode: .discharge,
              thermal: try .init(enabled: true))
    }
    func make(_ root: URL, fault: MockHardwareFault = .none) throws -> MockThermalDischargeCycle {
        try .init(directoryURL: root, snapshot: snapshot(), settings: settings(), now: 0,
                  simulationAllowed: true, fault: fault)
    }
    func saved(_ root: URL) throws -> JournalRecord? {
        try OperationJournal(directoryURL: root).startup().record
    }
    func force(_ c: MockThermalDischargeCycle) throws -> JournalRecord {
        XCTAssertTrue(try c.beginSampling(now: 0))
        let start = try c.evaluate(sample: .init(celsius: 32, acquiredAt: 0), now: 0)
        XCTAssertEqual(start.cycle.record?.operation, .forceDischarge)
        let done = try c.verify(now: 1)
        XCTAssertEqual(done.phase, .discharging)
        return try XCTUnwrap(done.cycle.record)
    }
    func testHotSampleInterruptsDischargeAndRestoresWithInhibition() throws {
        let root = try fixture()
        let c = try make(root)
        let forced = try force(c)
        XCTAssertFalse(try c.beginSampling(now: 9))
        XCTAssertEqual(c.status().phase, .discharging)
        XCTAssertEqual(try saved(root), forced)
        XCTAssertTrue(try c.beginSampling(now: 10))
        let ack = try c.evaluate(sample: .init(celsius: 40, acquiredAt: 10), chargePercent: 90, now: 10)
        XCTAssertEqual(ack.cycle.policyReason, .thermalDischargeInterrupted)
        XCTAssertEqual(ack.cycle.record?.operation, .restoreAdapter)
        XCTAssertEqual(ack.cycle.record?.inhibitCharging, true)
        XCTAssertNotEqual(ack.cycle.record?.id, forced.id)
        let done = try c.verify(now: 11)
        XCTAssertEqual(done.phase, .restored)
        XCTAssertEqual(done.cycle.snapshot?.powerSource, .adapter)
        XCTAssertEqual(done.cycle.snapshot?.isCharging, false)
        XCTAssertEqual(done.cycle.record?.phase, .verified)
        XCTAssertEqual(try saved(root), done.cycle.record)
        XCTAssertFalse(done.executionAuthorized)
        XCTAssertThrowsError(try c.beginSampling(now: 12))
    }
    func testMissingAndOldTemperatureRestoreConservatively() throws {
        for sample: ThermalSample? in [nil, .init(celsius: 32, acquiredAt: 0), .init(celsius: .nan, acquiredAt: 10)] {
            let c = try make(fixture())
            _ = try force(c)
            XCTAssertTrue(try c.beginSampling(now: 10))
            let ack = try c.evaluate(sample: sample, chargePercent: 90, now: 10)
            XCTAssertEqual(ack.sampling?.state, .unavailable)
            XCTAssertEqual(ack.cycle.record?.operation, .restoreAdapter)
            XCTAssertEqual(ack.cycle.record?.inhibitCharging, true)
            XCTAssertEqual(try c.verify(now: 11).phase, .restored)
        }
    }
    func testHotOrTimedOutInitialSamplePreventsForce() throws {
        for (sample, now) in [(ThermalSample(celsius: 42, acquiredAt: 0), 0.0),
                              (.init(celsius: 32, acquiredAt: 5), 5)] {
            let c = try make(fixture())
            XCTAssertTrue(try c.beginSampling(now: 0))
            let ack = try c.evaluate(sample: sample, now: now)
            XCTAssertEqual(ack.cycle.record?.operation, .inhibitCharging)
            XCTAssertEqual(try c.verify(now: now + 1).phase, .noDischarge)
        }
    }
    func testCoolTargetRestorationAndEscalationBeforeReadback() throws {
        for interrupted in [false, true] {
            let root = try fixture()
            let c = try make(root)
            _ = try force(c)
            XCTAssertTrue(try c.beginSampling(now: 10))
            let ack = try c.evaluate(sample: .init(celsius: 32, acquiredAt: 10), chargePercent: 80, now: 10)
            XCTAssertEqual(ack.cycle.record?.operation, .restoreAdapter)
            XCTAssertEqual(ack.cycle.record?.inhibitCharging, false)
            if interrupted {
                _ = try c.interruptTemperatureEvidence(now: 11)
                XCTAssertThrowsError(try c.verify(now: 11))
                XCTAssertEqual(c.status().phase, .reviewRequired)
                XCTAssertEqual(try saved(root)?.phase, .acknowledged)
                XCTAssertEqual(try saved(root)?.id, ack.cycle.record?.id)
            } else {
                XCTAssertEqual(try c.verify(now: 11).phase, .restored)
            }
        }
    }
    func testConstrainedRestoreSurvivesTemperatureInterruption() throws {
        let c = try make(fixture())
        _ = try force(c)
        XCTAssertTrue(try c.beginSampling(now: 10))
        _ = try c.evaluate(sample: .init(celsius: 42, acquiredAt: 10), chargePercent: 90, now: 10)
        let lost = try c.interruptTemperatureEvidence(now: 11)
        XCTAssertEqual(lost.sampling?.reason, .sourceInterrupted)
        let done = try c.verify(now: 11)
        XCTAssertEqual(done.phase, .restored)
        XCTAssertEqual(done.cycle.snapshot?.isCharging, false)
        XCTAssertEqual(done.cycle.record?.inhibitCharging, true)
    }
    func testInterruptedForceAcknowledgementCannotBecomeVerified() throws {
        let root = try fixture()
        let c = try make(root)
        XCTAssertTrue(try c.beginSampling(now: 0))
        _ = try c.evaluate(sample: .init(celsius: 32, acquiredAt: 0), now: 0)
        _ = try c.interruptTemperatureEvidence(now: 1)
        XCTAssertThrowsError(try c.verify(now: 1))
        XCTAssertEqual(c.status().phase, .reviewRequired)
        XCTAssertEqual(try saved(root)?.phase, .acknowledged)
        XCTAssertThrowsError(try c.beginSampling(now: 2))
    }
    func testSamplingTimeoutAtOwnerExpiryPreservesPriorCheckpoint() throws {
        let root = try fixture()
        let c = try make(root)
        let prior = try force(c)
        XCTAssertTrue(try c.beginSampling(now: 10))
        XCTAssertThrowsError(try c.evaluate(sample: .init(celsius: 32, acquiredAt: 15), chargePercent: 90, now: 15))
        XCTAssertEqual(c.status().phase, .reviewRequired)
        XCTAssertEqual(try saved(root), prior)
        XCTAssertThrowsError(try make(root))
    }
    func testFalseACKAndForeignSourceCannotEnableDischarge() throws {
        let root = try fixture()
        let c = try make(root, fault: .acknowledgeWithoutApplying)
        XCTAssertTrue(try c.beginSampling(now: 0))
        _ = try c.evaluate(sample: .init(celsius: 32, acquiredAt: 0), now: 0)
        XCTAssertThrowsError(try c.verify(now: 1))
        XCTAssertEqual(c.status().phase, .reviewRequired)
        XCTAssertEqual(try saved(root)?.phase, .acknowledged)
        let other = try fixture()
        XCTAssertThrowsError(try MockThermalDischargeCycle(directoryURL: other,
            snapshot: snapshot(source: .ioPowerSources), settings: settings(), now: 0, simulationAllowed: true))
        XCTAssertThrowsError(try MockThermalDischargeCycle(directoryURL: other,
            snapshot: snapshot(), settings: settings(), now: 0))
        XCTAssertNil(try saved(other))
    }
}
#endif

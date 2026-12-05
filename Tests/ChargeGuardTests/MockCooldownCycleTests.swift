import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHardware
import ChargeGuardHelperCore

#if os(macOS)
final class MockCooldownCycleTests: XCTestCase {
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func settings() throws -> PolicySettings {
        .init(enabled: true, limits: PolicySettings.defaults().limits, thermal: try .init(enabled: true))
    }
    func snapshot(_ soc: Double = 10, source: ReadingSource = .mock,
                  connection: AdapterConnection = .connected) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: .present,
              powerSource: .adapter, chargePercent: soc, isCharging: true, adapterConnection: connection)
    }
    func make(_ root: URL, soc: Double = 10, resumeFault: MockHardwareFault = .none) throws -> MockCooldownCycle {
        try .init(directoryURL: root, snapshot: snapshot(soc), settings: settings(), now: 0,
                  simulationAllowed: true, resumeFault: resumeFault)
    }
    func saved(_ root: URL) throws -> JournalRecord? {
        try OperationJournal(directoryURL: root).startup().record
    }
    @discardableResult
    func step(_ c: MockCooldownCycle, _ time: Double, _ temp: Double?, verify: Bool = true) throws -> CooldownStatus {
        if time > 0 { try c.refreshFixtureEvidence(now: time) }
        XCTAssertTrue(try c.beginSampling(now: time))
        let ack = try c.evaluate(sample: temp.map { .init(celsius: $0, acquiredAt: time) }, now: time)
        XCTAssertEqual(ack.phase, .awaitingReadback)
        return verify ? try c.verify(now: time + 1) : ack
    }
    func testDefault120SecondDwellRequiresDistinctSamplesAndVerifiedResume() throws {
        let root = try fixture()
        let c = try make(root)
        let hot = try step(c, 0, 40)
        XCTAssertEqual(hot.phase, .holding)
        XCTAssertEqual(hot.transaction.record?.operation, .inhibitCharging)
        let generation = hot.transaction.runtime.ownership.generation
        var previous = hot.transaction.record?.id
        for t in stride(from: 10, through: 120, by: 10) {
            let result = try step(c, Double(t), 37)
            XCTAssertEqual(result.phase, .holding)
            XCTAssertEqual(result.transaction.coolingSince, 10)
            XCTAssertEqual(result.transaction.runtime.ownership.generation, generation)
            XCTAssertNotEqual(result.transaction.record?.id, previous)
            previous = result.transaction.record?.id
        }
        let ack = try step(c, 130, 37, verify: false)
        XCTAssertEqual(ack.transaction.record?.operation, .allowCharging)
        XCTAssertEqual(ack.transaction.record?.phase, .acknowledged)
        let done = try c.verify(now: 131)
        XCTAssertEqual(done.phase, .completed)
        XCTAssertEqual(done.transaction.record?.phase, .verified)
        XCTAssertEqual(done.transaction.runtime.ownership.generation, generation)
        XCTAssertEqual(try saved(root), done.transaction.record)
        XCTAssertFalse(done.executionAuthorized)
        XCTAssertThrowsError(try c.beginSampling(now: 140))
        XCTAssertThrowsError(try make(root))
    }
    func testCoolingDoesNotOverrideUpperChargeLimit() throws {
        let c = try make(fixture(), soc: 85)
        _ = try step(c, 0, 42)
        for t in stride(from: 10, through: 120, by: 10) { _ = try step(c, Double(t), 36) }
        let done = try step(c, 130, 36)
        XCTAssertEqual(done.phase, .completed)
        XCTAssertFalse(done.transaction.thermalInhibitRequired)
        XCTAssertEqual(done.transaction.record?.operation, .inhibitCharging)
    }
    func testReheatHysteresisAndMissingResetDwell() throws {
        let c = try make(fixture())
        _ = try step(c, 0, 42)
        XCTAssertEqual(try step(c, 10, 37).transaction.coolingSince, 10)
        XCTAssertNil(try step(c, 20, 38).transaction.coolingSince)
        XCTAssertEqual(try step(c, 30, 36).transaction.coolingSince, 30)
        XCTAssertNil(try step(c, 40, 40).transaction.coolingSince)
        XCTAssertEqual(try step(c, 50, 36).transaction.coolingSince, 50)
        XCTAssertNil(try step(c, 60, nil).transaction.coolingSince)
        XCTAssertEqual(try step(c, 70, 36).transaction.coolingSince, 70)
        for t in stride(from: 80, through: 180, by: 10) {
            XCTAssertEqual(try step(c, Double(t), 36).phase, .holding)
        }
        XCTAssertEqual(try step(c, 190, 36).phase, .completed)
    }
    func testLongGapDoesNotCountAsContinuousCooling() throws {
        let c = try make(fixture())
        _ = try step(c, 0, 42)
        _ = try step(c, 10, 37)
        for t in stride(from: 20, through: 70, by: 10) {
            try c.refreshFixtureEvidence(now: Double(t))
        }
        let result = try step(c, 80, 37)
        XCTAssertEqual(result.phase, .holding)
        XCTAssertEqual(result.transaction.coolingSince, 80)
    }
    func testStaleSampleAndRequestTimeoutResetCooling() throws {
        let c = try make(fixture())
        _ = try step(c, 0, 42)
        _ = try step(c, 10, 36)
        try c.refreshFixtureEvidence(now: 20)
        XCTAssertTrue(try c.beginSampling(now: 20))
        let old = try c.evaluate(sample: .init(celsius: 36, acquiredAt: 10), now: 20)
        XCTAssertEqual(old.sampling?.reason, .outsideRequestWindow)
        XCTAssertNil(old.transaction.coolingSince)
        XCTAssertEqual(try c.verify(now: 21).phase, .holding)
        _ = try step(c, 30, 36)
        try c.refreshFixtureEvidence(now: 40)
        XCTAssertTrue(try c.beginSampling(now: 40))
        let late = try c.evaluate(sample: .init(celsius: 36, acquiredAt: 45), now: 45)
        XCTAssertEqual(late.sampling?.reason, .requestTimeout)
        XCTAssertNil(late.transaction.coolingSince)
        XCTAssertEqual(try c.verify(now: 46).phase, .holding)
        XCTAssertEqual(try step(c, 50, 36).transaction.coolingSince, 50)
    }
    func testExpiredOwnerCannotBeRenewedOrReplaceJournal() throws {
        let root = try fixture()
        let c = try make(root)
        let previous = try step(c, 0, 42).transaction.record
        XCTAssertThrowsError(try c.refreshFixtureEvidence(now: 15))
        XCTAssertEqual(c.status().phase, .reviewRequired)
        XCTAssertEqual(try saved(root), previous)
        XCTAssertThrowsError(try c.refreshFixtureEvidence(now: 16))
        XCTAssertThrowsError(try c.beginSampling(now: 16))
    }
    func testResumeFalseAckAndInterruptionPreserveUncertainCheckpoint() throws {
        for interrupted in [false, true] {
            let root = try fixture()
            let c = try make(root, resumeFault: interrupted ? .none : .acknowledgeWithoutApplying)
            _ = try step(c, 0, 42)
            for t in stride(from: 10, through: 120, by: 10) { _ = try step(c, Double(t), 36) }
            let ack = try step(c, 130, 36, verify: false)
            XCTAssertEqual(ack.transaction.record?.operation, .allowCharging)
            if interrupted { try c.interruptTemperatureEvidence(now: 131) }
            XCTAssertThrowsError(try c.verify(now: 131))
            XCTAssertEqual(c.status().phase, .reviewRequired)
            XCTAssertEqual(try saved(root)?.phase, .acknowledged)
            XCTAssertEqual(try saved(root)?.id, ack.transaction.record?.id)
        }
    }
    func testExplicitOptInAndForeignOrDisconnectedSourceDenied() throws {
        let root = try fixture()
        XCTAssertThrowsError(try MockCooldownCycle(directoryURL: root, snapshot: snapshot(),
            settings: settings(), now: 0))
        for s in [snapshot(source: .ioPowerSources), snapshot(connection: .disconnected)] {
            XCTAssertThrowsError(try MockCooldownCycle(directoryURL: root, snapshot: s,
                settings: settings(), now: 0, simulationAllowed: true))
        }
        XCTAssertNil(try saved(root))
    }
}
#endif

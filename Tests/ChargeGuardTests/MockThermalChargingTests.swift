import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHardware
import ChargeGuardHelperCore

#if os(macOS)
final class MockThermalChargingTests: XCTestCase {
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func snapshot(_ soc: Double = 10, source: ReadingSource = .mock,
                  power: PowerSource = .adapter, connected: AdapterConnection = .connected) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: .present,
              powerSource: power, chargePercent: soc, isCharging: power == .adapter,
              adapterConnection: connected)
    }
    func settings() throws -> PolicySettings {
        .init(enabled: true, limits: PolicySettings.defaults().limits, thermal: try .init(enabled: true))
    }
    func make(_ root: URL, soc: Double = 10, fault: MockHardwareFault = .none) throws -> MockThermalChargingTransaction {
        let tx = try MockThermalChargingTransaction(directoryURL: root, snapshot: snapshot(soc),
            settings: settings(), now: 0, simulationAllowed: true, fault: fault)
        _ = try tx.beginSampling(now: 0)
        return tx
    }
    func checkpoint(_ root: URL) throws -> JournalRecord? {
        try OperationJournal(directoryURL: root).startup().record
    }
    func testOverheatOverridesLowChargeAndPersistsVerifiedInhibit() throws {
        let root = try fixture()
        let tx = try make(root)
        let ack = try tx.evaluate(sample: .init(celsius: 40, acquiredAt: 0), now: 1)
        XCTAssertEqual(ack.sampling?.state, .fresh)
        XCTAssertEqual(ack.transaction.policyReason, .thermalProtection)
        XCTAssertTrue(ack.transaction.thermalInhibitRequired)
        XCTAssertEqual(ack.transaction.record?.operation, .inhibitCharging)
        XCTAssertEqual(ack.transaction.record?.phase, .acknowledged)
        XCTAssertEqual(try checkpoint(root), ack.transaction.record)
        let done = try tx.verify(now: 2)
        XCTAssertEqual(done.phase, .verified)
        XCTAssertEqual(done.transaction.record?.id, ack.transaction.record?.id)
        XCTAssertEqual(done.transaction.record?.phase, .verified)
        XCTAssertEqual(try checkpoint(root), done.transaction.record)
        XCTAssertFalse(done.executionAuthorized)
        XCTAssertThrowsError(try tx.evaluate(sample: nil, now: 3))
        XCTAssertThrowsError(try make(root))
    }
    func testNormalTemperatureUsesOrdinaryThresholdPolicy() throws {
        for (soc, expected) in [(10.0, JournalOperation.allowCharging), (85, .inhibitCharging)] {
            let tx = try make(fixture(), soc: soc)
            let ack = try tx.evaluate(sample: .init(celsius: 36, acquiredAt: 0), now: 1)
            XCTAssertFalse(ack.transaction.thermalInhibitRequired)
            XCTAssertEqual(ack.transaction.record?.operation, expected)
            XCTAssertEqual(try tx.verify(now: 2).phase, .verified)
        }
    }
    func testMissingInvalidAndFutureSampleConservativelyInhibit() throws {
        let samples: [ThermalSample?] = [nil, .init(celsius: .nan, acquiredAt: 0),
            .init(celsius: 36, acquiredAt: 2), .init(celsius: 36, acquiredAt: -1)]
        for sample in samples {
            let tx = try make(fixture())
            let ack = try tx.evaluate(sample: sample, now: 1)
            XCTAssertEqual(ack.sampling?.state, .unavailable)
            XCTAssertTrue(ack.transaction.thermalInhibitRequired)
            XCTAssertEqual(ack.transaction.record?.operation, .inhibitCharging)
            XCTAssertEqual(try tx.verify(now: 2).phase, .verified)
        }
    }
    func testSamplingTimeoutCannotUseLateCoolValue() throws {
        let tx = try make(fixture())
        let ack = try tx.evaluate(sample: .init(celsius: 30, acquiredAt: 5), now: 5)
        XCTAssertEqual(ack.sampling?.reason, .requestTimeout)
        XCTAssertNil(ack.sampling?.evidence)
        XCTAssertTrue(ack.transaction.thermalInhibitRequired)
        XCTAssertEqual(ack.transaction.record?.operation, .inhibitCharging)
        XCTAssertEqual(try tx.verify(now: 6).phase, .verified)
    }
    func testNoCommandWhenAdapterDisconnected() throws {
        let root = try fixture()
        let tx = try MockThermalChargingTransaction(directoryURL: root,
            snapshot: snapshot(power: .battery, connected: .disconnected),
            settings: settings(), now: 0, simulationAllowed: true)
        _ = try tx.beginSampling(now: 0)
        let result = try tx.evaluate(sample: .init(celsius: 42, acquiredAt: 0), now: 1)
        XCTAssertEqual(result.phase, .noOperation)
        XCTAssertTrue(result.transaction.thermalInhibitRequired)
        XCTAssertNil(try checkpoint(root))
    }
    func testFalseAckAndUnavailableReadbackKeepCheckpoint() throws {
        for fault in [MockHardwareFault.acknowledgeWithoutApplying, .readbackUnavailable] {
            let root = try fixture()
            let tx = try make(root, fault: fault)
            _ = try tx.evaluate(sample: .init(celsius: 42, acquiredAt: 0), now: 1)
            XCTAssertThrowsError(try tx.verify(now: 2))
            XCTAssertEqual(tx.status().phase, .reviewRequired)
            XCTAssertEqual(try checkpoint(root)?.phase, .acknowledged)
            XCTAssertThrowsError(try tx.verify(now: 3))
        }
    }
    func testLostAckAndExpiredOwnerNeverClaimProtectionVerified() throws {
        let root = try fixture()
        let tx = try make(root, fault: .loseAcknowledgementAfterApply)
        XCTAssertThrowsError(try tx.evaluate(sample: .init(celsius: 42, acquiredAt: 0), now: 1))
        XCTAssertEqual(tx.status().phase, .reviewRequired)
        XCTAssertEqual(try checkpoint(root)?.phase, .prepared)
        let expiredRoot = try fixture()
        let expired = try make(expiredRoot)
        XCTAssertThrowsError(try expired.evaluate(sample: nil, now: 15))
        XCTAssertEqual(expired.status().phase, .reviewRequired)
        XCTAssertNil(try checkpoint(expiredRoot))
    }
    func testDefaultRealSourceAndOrdinaryThermalPathRejected() throws {
        let root = try fixture()
        XCTAssertThrowsError(try MockThermalChargingTransaction(directoryURL: root,
            snapshot: snapshot(), settings: settings(), now: 0))
        XCTAssertThrowsError(try MockThermalChargingTransaction(directoryURL: root,
            snapshot: snapshot(source: .ioPowerSources), settings: settings(), now: 0, simulationAllowed: true))
        let ordinary = try MockChargingTransaction(directoryURL: root, snapshot: snapshot(), now: 0, simulationAllowed: true)
        XCTAssertThrowsError(try ordinary.start(settings: settings(), now: 0)) {
            XCTAssertEqual($0 as? ChargingTransactionError, .unsupportedPolicy)
        }
        XCTAssertNil(try checkpoint(root))
    }
}
#endif

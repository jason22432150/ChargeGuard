import Foundation
import XCTest
import ChargeGuardCore
@testable import ChargeGuardMonitoring

final class BatteryTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 0)
    func testPercentage() {
        XCTAssertEqual(BatterySnapshot.percentage(current: 40, maximum: 80), 50)
        XCTAssertEqual(BatterySnapshot.percentage(current: 0, maximum: 100), 0)
        XCTAssertEqual(BatterySnapshot.percentage(current: 100, maximum: 100), 100)
        XCTAssertNil(BatterySnapshot.percentage(current: nil, maximum: 100))
        XCTAssertNil(BatterySnapshot.percentage(current: 1, maximum: 0))
        XCTAssertNil(BatterySnapshot.percentage(current: -1, maximum: 100))
        XCTAssertNil(BatterySnapshot.percentage(current: 101, maximum: 100))
    }
    func testNonFiniteAndInvalidValues() {
        for number in [Double.nan, .infinity, -1, 101] {
            XCTAssertNil(BatterySnapshot(sampledAt: date, source: .mock, presence: .present,
                                        chargePercent: number).chargePercent)
        }
    }
    func testNoBatteryAndUPS() {
        let value = PowerSourceParser.parse([.init(isInternal: false, isPresent: true,
            current: 80, maximum: 100)], at: date, source: .mock)
        XCTAssertEqual(value.presence, .absent)
        XCTAssertNil(value.chargePercent)
        XCTAssertEqual(value.powerSource, .unknown)
    }
    func testAmbiguousOrMissingBatteryDescription() {
        let internalBattery = RawPowerSource(isInternal: true, isPresent: true)
        for entries in [[RawPowerSource(isInternal: nil, isPresent: nil)],
                        [.init(isInternal: true, isPresent: nil)],
                        [internalBattery, internalBattery],
                        [internalBattery, .init(isInternal: nil, isPresent: nil)]] {
            XCTAssertEqual(PowerSourceParser.parse(entries, at: date, source: .mock).presence, .unknown)
        }
    }
    func testKnownAbsentBattery() {
        XCTAssertEqual(PowerSourceParser.parse([.init(isInternal: true, isPresent: false)],
            at: date, source: .mock).presence, .absent)
    }
    func testStrictNumberParsing() {
        XCTAssertEqual(PowerSourceParser.integer(NSNumber(value: 42)), 42)
        XCTAssertNil(PowerSourceParser.integer(NSNumber(value: true)))
        XCTAssertNil(PowerSourceParser.integer(NSNumber(value: 1.5)))
        XCTAssertNil(PowerSourceParser.integer(NSNumber(value: Double.infinity)))
        XCTAssertNil(PowerSourceParser.integer("42"))
        XCTAssertEqual(PowerSourceParser.boolean(NSNumber(value: true)), true)
        XCTAssertNil(PowerSourceParser.boolean(NSNumber(value: 1)))
    }
    func testMockScenarios() {
        let charging = MockBatteryReader(scenario: .charging).snapshot()
        XCTAssertEqual(charging.source, .mock)
        XCTAssertEqual(charging.chargePercent, 60)
        XCTAssertEqual(charging.isCharging, true)
        XCTAssertEqual(charging.minutesToFull, 45)
        XCTAssertNil(charging.minutesToEmpty)
        let holding = MockBatteryReader(scenario: .holding).snapshot()
        XCTAssertEqual(holding.chargePercent, 80)
        XCTAssertEqual(holding.isCharging, false)
        XCTAssertNil(holding.minutesToFull)
        let discharge = MockBatteryReader(scenario: .discharging).snapshot()
        XCTAssertEqual(discharge.powerSource, .battery)
        XCTAssertEqual(discharge.minutesToEmpty, 120)
        XCTAssertEqual(MockBatteryReader(scenario: .absent).snapshot().presence, .absent)
        XCTAssertNil(MockBatteryReader(scenario: .invalid).snapshot().chargePercent)
    }
    func testTimeSentinelsAndPowerMismatch() {
        let value = BatterySnapshot(sampledAt: date, source: .mock, presence: .present,
            powerSource: .adapter, isCharging: true, minutesToEmpty: 10, minutesToFull: -1)
        XCTAssertNil(value.minutesToEmpty)
        XCTAssertNil(value.minutesToFull)
    }
    func testAbsentStripsMeasurements() {
        let value = BatterySnapshot(sampledAt: date, source: .mock, presence: .absent,
            powerSource: .adapter, chargePercent: 99, isCharging: true, minutesToFull: 1)
        XCTAssertNil(value.chargePercent)
        XCTAssertNil(value.isCharging)
        XCTAssertNil(value.minutesToFull)
        XCTAssertEqual(value.powerSource, .unknown)
    }
    func testUnknownJSONIsNotZero() throws {
        let snapshot = MockBatteryReader(scenario: .invalid).snapshot()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        XCTAssertNil(json["chargePercent"])
        XCTAssertEqual(json["source"] as? String, "mock")
    }
}

import Foundation
import XCTest
@testable import ChargeGuardCore

final class BatteryDetailPresentationTests: XCTestCase {
    let date = Date(timeIntervalSince1970: 0)
    func metric(_ value: Double, _ unit: String, _ key: String) -> BatteryMetric {
        .init(value: value, unit: unit, source: "AppleSmartBattery." + key)
    }
    func details(current: Double = 1000, time: Double = 1) -> BatteryDetails {
        .init(sampledAt: date.addingTimeInterval(time),
              currentCapacity: metric(4000, "mAh", "AppleRawCurrentCapacity"),
              designCapacity: metric(5000, "mAh", "DesignCapacity"),
              fullChargeCapacity: metric(5100, "mAh", "AppleRawMaxCapacity"),
              nominalCapacity: metric(5200, "mAh", "NominalChargeCapacity"),
              estimatedCapacityHealth: metric(5, "%", "Bogus"),
              cycleCount: metric(270, "cycles", "CycleCount"),
              voltage: metric(12000, "mV", "Voltage"),
              current: metric(current, "mA", "Amperage"),
              estimatedBatteryPower: metric(999, "W", "Bogus"))
    }
    func battery(_ d: BatteryDetails?, power: PowerSource = .adapter, charging: Bool? = true,
                 source: ReadingSource = .ioPowerSources, presence: BatteryPresence = .present) -> BatterySnapshot {
        .init(sampledAt: date, source: source, presence: presence, powerSource: power,
              chargePercent: 80, isCharging: charging, minutesToEmpty: 125, minutesToFull: 65,
              details: d, systemHealth: .good)
    }
    func update(_ id: UUID, _ reason: MonitorReason, _ seq: Int, _ gen: Int, _ t: Double,
                _ b: BatterySnapshot?) -> MonitorUpdate {
        .init(reason: reason, freshness: b == nil ? .stale : .fresh, snapshot: b,
              stamp: .init(sessionID: id, generation: gen, sequence: seq,
                           acquiredAt: reason == .sleep ? nil : t, emittedAt: t))
    }
    func presentation(_ b: BatterySnapshot) throws -> ReadOnlyPresentation {
        try ReadOnlyPresentationSession().consume(update(UUID(), .startup, 1, 0, 0, b))
    }
    func testValidatedDetailsAndSeparateSystemHealth() throws {
        let p = try presentation(battery(details()))
        let d = try XCTUnwrap(p.diagnosticDetails)
        XCTAssertEqual(p.systemHealth, .good)
        XCTAssertEqual(d.currentCapacity?.value, 4000)
        XCTAssertEqual(d.nominalCapacity?.value, 5200)
        XCTAssertEqual(d.estimatedCapacityHealth?.value, 102)
        XCTAssertEqual(d.cycleCount?.value, 270)
        XCTAssertEqual(d.estimatedBatteryPower?.value, 12)
        XCTAssertFalse(d.physicallyVerified)
        XCTAssertFalse(p.executionAuthorized)
    }
    func testWrongUnitSourceNonfiniteAndNormalizedFieldsAreOmitted() throws {
        let d = BatteryDetails(sampledAt: date,
            currentCapacity: metric(80, "mAh", "CurrentCapacity"),
            designCapacity: metric(5000, "%", "DesignCapacity"),
            fullChargeCapacity: .init(value: 5000, unit: "mAh", source: "untrusted.AppleRawMaxCapacity"),
            cycleCount: metric(1.5, "cycles", "CycleCount"),
            voltage: metric(.infinity, "mV", "Voltage"),
            current: metric(1000, "mA", "Amperage"))
        let result = try XCTUnwrap(presentation(battery(d)).diagnosticDetails)
        XCTAssertNil(result.currentCapacity)
        XCTAssertNil(result.designCapacity)
        XCTAssertNil(result.fullChargeCapacity)
        XCTAssertNil(result.estimatedCapacityHealth)
        XCTAssertNil(result.cycleCount)
        XCTAssertNil(result.voltage)
        XCTAssertNil(result.estimatedBatteryPower)
        XCTAssertEqual(result.current?.value, 1000)
    }
    func testPowerSignAndContradictoryState() throws {
        XCTAssertEqual(try presentation(battery(details(current: -1000), power: .battery, charging: false))
            .diagnosticDetails?.estimatedBatteryPower?.value, -12)
        XCTAssertNil(try presentation(battery(details(current: -1000))).diagnosticDetails?.estimatedBatteryPower)
        XCTAssertEqual(try presentation(battery(details(current: 0), charging: false))
            .diagnosticDetails?.estimatedBatteryPower?.value, 0)
        XCTAssertNil(try presentation(battery(details(), power: .battery, charging: true))
            .diagnosticDetails?.estimatedBatteryPower)
    }
    func testDiagnosticDateWindowRejectsOldOrSlowDetails() throws {
        for t in [-1.0, 5, 100, Double.nan] {
            let p = try presentation(battery(details(time: t)))
            XCTAssertNil(p.diagnosticDetails)
            XCTAssertEqual(p.systemHealth, .good)
        }
    }
    func testEstimatesDistinguishFullEmptyAndExternalPower() throws {
        XCTAssertEqual(BatteryPanelEstimate.evaluate(try presentation(battery(nil))), .untilFull(65))
        XCTAssertEqual(BatteryPanelEstimate.evaluate(try presentation(battery(nil, power: .battery, charging: false))), .untilEmpty(125))
        XCTAssertEqual(BatteryPanelEstimate.evaluate(try presentation(battery(nil, charging: false))), .externalPower)
        XCTAssertEqual(BatteryPanelEstimate.evaluate(try presentation(battery(nil, charging: nil))), .unavailable)
        XCTAssertEqual(BatteryPanelEstimate.evaluate(nil), .unavailable)
    }
    func testMissingDetailsAndAbsentOrMockBatteryDoNotCarryHealth() throws {
        XCTAssertNil(try presentation(battery(nil)).diagnosticDetails)
        let absent = try presentation(battery(details(), presence: .absent))
        XCTAssertNil(absent.systemHealth)
        XCTAssertNil(absent.diagnosticDetails)
        let mock = try presentation(battery(details(), source: .mock))
        XCTAssertEqual(mock.phase, .fault)
        XCTAssertNil(mock.systemHealth)
        XCTAssertNil(mock.diagnosticDetails)
    }
    func testSleepWakeAndExpiryClearAllDetailValues() throws {
        let s = try ReadOnlyPresentationSession(), id = UUID()
        XCTAssertNotNil(s.consume(update(id, .startup, 1, 0, 0, battery(details()))).diagnosticDetails)
        let asleep = s.consume(update(id, .sleep, 2, 1, 1, nil))
        XCTAssertNil(asleep.diagnosticDetails)
        XCTAssertNil(asleep.systemHealth)
        XCTAssertEqual(BatteryPanelEstimate.evaluate(asleep), .unavailable)
        let wake = s.consume(update(id, .wake, 3, 2, 100, battery(nil)))
        XCTAssertNil(wake.diagnosticDetails)
        XCTAssertEqual(wake.systemHealth, .good)
        XCTAssertNotNil(s.consume(update(id, .powerEvent, 4, 2, 110, battery(details()))).diagnosticDetails)
        let stale = s.presentation(now: 170)
        XCTAssertNil(stale.diagnosticDetails)
        XCTAssertNil(stale.systemHealth)
        XCTAssertEqual(BatteryPanelEstimate.evaluate(stale), .unavailable)
    }
    func testMissingNewDetailsAndReplayNeverRetainPrevious() throws {
        let s = try ReadOnlyPresentationSession(), id = UUID()
        _ = s.consume(update(id, .startup, 1, 0, 0, battery(details())))
        XCTAssertNil(s.consume(update(id, .powerEvent, 2, 0, 1, battery(nil))).diagnosticDetails)
        let fault = s.consume(update(id, .powerEvent, 2, 0, 1, battery(details())))
        XCTAssertEqual(fault.phase, .fault)
        XCTAssertNil(fault.diagnosticDetails)
        XCTAssertNil(fault.systemHealth)
        XCTAssertNil(s.stop().diagnosticDetails)
    }
}

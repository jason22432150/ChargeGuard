import Foundation
import XCTest
import ChargeGuardCore
@testable import ChargeGuardMonitoring

final class BatteryDetailsTests: XCTestCase {
    let date = Date(timeIntervalSince1970: 0)
    func parse(_ layers: [RegistryLayer], scenario: MockBatteryReader.Scenario = .charging) -> BatteryDetails {
        BatteryDetailsParser.parse(layers, at: date, basic: MockBatteryReader(scenario: scenario).snapshot())
    }
    func testNestedLayoutAndProvenance() {
        let d = parse([
            .init(path: "root", values: ["CurrentCapacity": 80, "MaxCapacity": 100, "CycleCount": 270]),
            .init(path: "root.BatteryData", values: ["DesignCapacity": 6075, "FullChargeCapacity": 4701, "RemainingCapacity": 3590]),
            .init(path: "pack.BatteryData", values: ["Temperature": 3079])
        ])
        XCTAssertEqual(d.designCapacity?.value, 6075)
        XCTAssertEqual(d.fullChargeCapacity?.source, "root.BatteryData.FullChargeCapacity")
        XCTAssertEqual(d.temperature?.value, 30.79)
        XCTAssertEqual(d.currentCapacity?.value, 3590)
        XCTAssertEqual(d.cycleCount?.value, 270)
        XCTAssertEqual(d.verification, "diagnostic-unverified")
    }
    func testNormalizedValuesNotMAh() {
        let d = parse([.init(path: "root", values: ["CurrentCapacity": 80, "MaxCapacity": 100])])
        XCTAssertNil(d.currentCapacity)
        XCTAssertNil(d.fullChargeCapacity)
        XCTAssertNil(d.estimatedCapacityHealth)
    }
    func testInvalidAndMissing() {
        let d = parse([.init(path: "root", values: ["DesignCapacity": 0, "CycleCount": true,
            "Temperature": 0, "Voltage": -1, "Amperage": 1.5, "AppleRawMaxCapacity": 100])])
        XCTAssertNil(d.designCapacity)
        XCTAssertNil(d.cycleCount)
        XCTAssertNil(d.temperature)
        XCTAssertNil(d.voltage)
        XCTAssertNil(d.current)
        XCTAssertNil(d.fullChargeCapacity)
    }
    func testWrappedCurrentAndPower() {
        let wrapped = NSNumber(value: UInt64(bitPattern: -1250))
        XCTAssertEqual(BatteryDetailsParser.integer(wrapped, signedCurrent: true), -1250)
        XCTAssertNil(BatteryDetailsParser.integer(wrapped))
        let d = parse([.init(path: "root", values: ["Voltage": 12000, "Amperage": wrapped])], scenario: .discharging)
        XCTAssertEqual(d.current?.value, -1250)
        XCTAssertEqual(d.estimatedBatteryPower?.value, -15)
    }
    func testConflictingCurrentSuppressesPower() {
        let d = parse([.init(path: "root", values: ["Voltage": 12000, "Amperage": -2000])])
        XCTAssertEqual(d.current?.value, -2000)
        XCTAssertNil(d.estimatedBatteryPower)
    }
    func testHealthIsNotClampedOrOfficial() {
        let d = parse([.init(path: "root", values: ["DesignCapacity": 5000, "AppleRawMaxCapacity": 5100,
            "NominalChargeCapacity": 5200])])
        XCTAssertEqual(d.estimatedCapacityHealth?.value, 102)
        XCTAssertEqual(d.nominalCapacity?.value, 5200)
    }
    func testInvalidPrimaryFallsBack() {
        let d = parse([.init(path: "root", values: ["Temperature": 0]),
                       .init(path: "pack.BatteryData", values: ["Temperature": 3100])])
        XCTAssertEqual(d.temperature?.value, 31)
        XCTAssertEqual(d.temperature?.source, "pack.BatteryData.Temperature")
    }
    func testMockDetailsAndAbsent() {
        XCTAssertEqual(MockBatteryReader(scenario: .charging).snapshot().details?.estimatedBatteryPower?.value, 24)
        XCTAssertEqual(MockBatteryReader(scenario: .holding).snapshot().details?.estimatedBatteryPower?.value, 0)
        XCTAssertEqual(MockBatteryReader(scenario: .discharging).snapshot().details?.estimatedBatteryPower?.value, -12)
        XCTAssertNil(MockBatteryReader(scenario: .absent).snapshot().details)
        XCTAssertNil(MockBatteryReader(scenario: .invalid).snapshot().details)
    }
}

import Foundation
import XCTest
import ChargeGuardCore
@testable import ChargeGuardHardware

final class ThermalEvidenceTests: XCTestCase {
    func snapshot(_ value: Double? = 36, unit: String = "C",
                  sensor: String = "AppleSmartBattery.Temperature",
                  source: ReadingSource = .ioPowerSources, presence: BatteryPresence = .present,
                  detailAt: Double = 1) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: presence,
              powerSource: .adapter, chargePercent: 80, isCharging: false,
              details: .init(sampledAt: Date(timeIntervalSince1970: detailAt),
                temperature: value.map { .init(value: $0, unit: unit, source: sensor) }))
    }
    func testAllKnownRegistryPathsRemainDiagnosticOnly() {
        for source in ["AppleSmartBattery.Temperature", "AppleSmartBattery.BatteryData.Temperature",
                       "AppleSmartBatteryPack.BatteryData.Temperature"] {
            let e = ThermalEvidenceEvaluator.registry(snapshot: snapshot(sensor: source))
            XCTAssertEqual(e.status, .diagnosticOnly)
            XCTAssertEqual(e.candidateCelsius, 36)
            XCTAssertEqual(e.sensor, source)
            XCTAssertFalse(e.physicallyVerified)
            XCTAssertFalse(e.usableForPhysicalPolicy)
            XCTAssertFalse(e.executionAuthorized)
            XCTAssertNil(e.simulationSample(now: 1, simulationAllowed: true))
        }
    }
    func testInvalidSourceAndUnitCannotBecomeCandidate() {
        for s in [snapshot(unit: "K"), snapshot(sensor: "TB0T"),
                  snapshot(sensor: "AppleSmartBattery.Temperature.extra"), snapshot(source: .mock),
                  snapshot(source: .unsupported)] {
            let e = ThermalEvidenceEvaluator.registry(snapshot: s)
            XCTAssertEqual(e.status, .invalidProvenance)
            XCTAssertNil(e.candidateCelsius)
        }
    }
    func testInvalidRegistryValuesAreNotEncoded() throws {
        for v in [Double.nan, .infinity, -1, 0, 91] {
            let e = ThermalEvidenceEvaluator.registry(snapshot: snapshot(v))
            XCTAssertEqual(e.status, .invalidValue)
            XCTAssertNil(e.candidateCelsius)
            XCTAssertNoThrow(try JSONEncoder().encode(e))
        }
    }
    func testMissingAndInvalidObservationOrder() {
        for s in [snapshot(nil), snapshot(presence: .absent), snapshot(presence: .unknown)] {
            XCTAssertEqual(ThermalEvidenceEvaluator.registry(snapshot: s).status, .missing)
        }
        let e = ThermalEvidenceEvaluator.registry(snapshot: snapshot(detailAt: -1))
        XCTAssertEqual(e.status, .invalidClock)
        XCTAssertNil(e.candidateCelsius)
    }
    func testExplicitSimulationRequiresOptInAndFreshness() throws {
        let e = ThermalEvidenceEvaluator.simulation(.init(celsius: 40, acquiredAt: 10), now: 10)
        XCTAssertEqual(e.status, .simulationOnly)
        XCTAssertNil(e.simulationSample(now: 10))
        let sample = try XCTUnwrap(e.simulationSample(now: 70, simulationAllowed: true))
        XCTAssertEqual(sample.celsius, 40)
        XCTAssertEqual(sample.acquiredAt, 10)
        for now in [9.0, 71, .nan, .infinity] {
            XCTAssertNil(e.simulationSample(now: now, simulationAllowed: true))
        }
        XCTAssertFalse(e.usableForPhysicalPolicy)
    }
    func testInvalidExplicitSimulationCannotProducePolicySample() {
        for v in [Double.nan, .infinity, -1, 91] {
            let e = ThermalEvidenceEvaluator.simulation(.init(celsius: v, acquiredAt: 0), now: 0)
            XCTAssertEqual(e.status, .invalidValue)
            XCTAssertNil(e.simulationSample(now: 0, simulationAllowed: true))
        }
        for (at, now) in [(1.0, 0.0), (-1, 0), (0, 61), (0, .nan)] {
            let e = ThermalEvidenceEvaluator.simulation(.init(celsius: 36, acquiredAt: at), now: now)
            XCTAssertEqual(e.status, .invalidClock)
        }
        XCTAssertEqual(ThermalEvidenceEvaluator.simulation(nil, now: 0).status, .missing)
    }
    func testExplicitSimulationDoesNotAuthorizeRealPolicy() throws {
        let e = ThermalEvidenceEvaluator.simulation(.init(celsius: 42, acquiredAt: 0), now: 0)
        let settings = PolicySettings(enabled: true, limits: PolicySettings.defaults().limits,
                                      thermal: try .init(enabled: true))
        let sample = e.simulationSample(now: 0, simulationAllowed: true)
        let real = PolicyEngine.evaluate(.init(settings: settings, freshness: .fresh,
            snapshot: snapshot(), thermalSample: sample, monotonicNow: 0))
        XCTAssertEqual(real.intent, .none)
        XCTAssertFalse(real.executionAuthorized)
        let mock = PolicyEngine.evaluate(.init(settings: settings, freshness: .fresh,
            snapshot: snapshot(source: .mock), thermalSample: sample, monotonicNow: 0))
        XCTAssertEqual(mock.intent, .none) // adapter connection is unknown
        XCTAssertEqual(mock.thermal.status, .overheated)
        XCTAssertFalse(mock.executionAuthorized)
    }
    func testDiagnosticReportsSeparateSMCFixtureAndExplicitTemperature() throws {
        struct Reader: BatteryReading {
            let value: BatterySnapshot
            func snapshot() -> BatterySnapshot { value }
        }
        let system = ThermalDiagnostics.system(reader: Reader(value: snapshot()))
        XCTAssertFalse(system.simulated)
        XCTAssertNil(system.smc)
        XCTAssertEqual(system.evidence.status, .diagnosticOnly)
        let fixture = ThermalDiagnostics.fixture()
        XCTAssertTrue(fixture.simulated)
        XCTAssertEqual(fixture.evidence.candidateCelsius, 36)
        XCTAssertEqual(fixture.smc?.readings.first?.candidateCelsius, 32.5)
        XCTAssertTrue(fixture.smc?.readings.allSatisfy { !$0.usableForPolicy } == true)
        for report in [system, fixture] {
            XCTAssertFalse(report.physicalSensorVerified)
            XCTAssertFalse(report.physicalPolicyAvailable)
            XCTAssertFalse(report.executionAuthorized)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try encoder.encode(fixture), try encoder.encode(ThermalDiagnostics.fixture()))
    }
}

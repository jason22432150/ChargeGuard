import Foundation
import XCTest
import ChargeGuardCore

final class ScenarioRunnerTests: XCTestCase {
    func testAllFixturesPassAndAreDeterministic() throws {
        for scenario in SimulationScenario.allCases {
            let report = ScenarioRunner.run(scenario)
            XCTAssertTrue(report.passed, "\(scenario): \(report.violations)")
            XCTAssertFalse(report.records.isEmpty)
            XCTAssertEqual(report, ScenarioRunner.run(scenario))
            XCTAssertTrue(report.records.allSatisfy { !$0.executionAuthorized })
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            XCTAssertEqual(try encoder.encode(report), try encoder.encode(ScenarioRunner.run(scenario)))
        }
    }
    func testHysteresisSequence() {
        XCTAssertEqual(ScenarioRunner.run(.hysteresis).records.map(\.intent),
                       [.allowCharging, .allowCharging, .inhibitCharging, .inhibitCharging, .allowCharging])
    }
    func testRestoreRequiresExplicitAckAndNewObservation() {
        let report = ScenarioRunner.run(.dischargeRecovery)
        XCTAssertEqual(report.records.filter { $0.reason == .recoveryVerified }.map(\.label), ["post-ack-readback"])
        XCTAssertEqual(report.records.compactMap { $0.attempt?.id }, [1])
    }
    func testFaultInjectionExhaustsBudget() {
        let report = ScenarioRunner.run(.recoveryTimeout)
        XCTAssertEqual(report.records.compactMap { $0.attempt?.number }, [1, 2, 3])
        XCTAssertEqual(report.records.last?.reason, .faultLatched)
    }
    func testThermalAndSleepFixtures() {
        let thermal = ScenarioRunner.run(.thermalConflict)
        XCTAssertEqual(thermal.records.map(\.inhibitCharging), [true, true, true, false])
        let sleep = ScenarioRunner.run(.sleepWake)
        XCTAssertEqual(sleep.records.compactMap { $0.attempt?.id }, [1, 2])
        XCTAssertEqual(sleep.records.last?.reason, .recoveryVerified)
        XCTAssertEqual(ScenarioRunner.run(.thermalEscalation).records.last?.status, .fault)
    }
    func testJSONContract() throws {
        let report = ScenarioRunner.run(.hysteresis)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
        XCTAssertEqual(json["schemaVersion"] as? Int, 1)
        XCTAssertEqual(json["simulated"] as? Bool, true)
        XCTAssertEqual(json["passed"] as? Bool, true)
        XCTAssertEqual(json["executionAuthorized"] as? Bool, false)
    }
}

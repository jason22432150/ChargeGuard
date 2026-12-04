import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardMonitoring

final class DiagnosticsTests: XCTestCase {
    func host(_ arch: Architecture = .arm64, arm: Bool? = true, translated: Bool? = false,
              platform: Platform = .macOS) -> HostIdentity {
        HostIdentity(platform: platform, osVersion: "15.0", processArchitecture: arch,
                     arm64Available: arm, translated: translated)
    }

    func testArchitectureAndRosetta() {
        XCTAssertEqual(host().hardwareArchitecture, .arm64)
        XCTAssertEqual(host(.x86_64, arm: nil, translated: true).hardwareArchitecture, .arm64)
        XCTAssertEqual(host(.x86_64, arm: false).hardwareArchitecture, .x86_64)
        XCTAssertEqual(host(.x86_64, arm: nil, translated: nil).hardwareArchitecture, .unknown)
        XCTAssertEqual(host(platform: .unsupported).hardwareArchitecture, .unknown)
    }
    func testMockCannotAuthorizeControl() {
        for scenario in MockBatteryReader.Scenario.allCases {
            let report = DiagnosticReport(host: host(), snapshot: MockBatteryReader(scenario: scenario).snapshot())
            XCTAssertEqual(report.capabilities.count, Capability.allCases.count)
            XCTAssertEqual(report.capabilities.first?.evidence, .simulated)
            XCTAssertTrue(report.capabilities.allSatisfy { !$0.controlAuthorized })
            XCTAssertTrue(report.capabilities.dropFirst().allSatisfy { $0.evidence == .unknown })
            XCTAssertTrue(report.diagnostics.contains { $0.code == .mockData })
        }
    }
    func testNoBatteryAndUnknownAreDifferent() {
        for presence in [BatteryPresence.absent, .unknown, .present] {
            let snapshot = BatterySnapshot(sampledAt: Date(), source: .ioPowerSources, presence: presence)
            let report = DiagnosticReport(host: host(), snapshot: snapshot)
            XCTAssertEqual(report.capabilities.first?.evidence, presence == .absent ? .unsupported : .unknown)
            let code: DiagnosticCode = presence == .absent ? .noInternalBattery :
                presence == .unknown ? .batteryPresenceUnknown : .chargePercentUnavailable
            XCTAssertTrue(report.diagnostics.contains { $0.code == code })
            XCTAssertTrue(report.capabilities.allSatisfy { !$0.controlAuthorized })
        }
    }
    func testObservedReadIsNotHardwareQualification() {
        let snapshot = BatterySnapshot(sampledAt: Date(), source: .ioPowerSources,
                                       presence: .present, chargePercent: 80)
        let report = DiagnosticReport(host: host(), snapshot: snapshot)
        XCTAssertEqual(report.capabilities.first?.evidence, .observed)
        XCTAssertTrue(report.capabilities.dropFirst().allSatisfy { $0.evidence == .unknown })
        XCTAssertTrue(report.capabilities.allSatisfy { !$0.controlAuthorized })
    }
    func testHealthCategoryStrictAndSeparate() {
        XCTAssertEqual(SystemBatteryHealth.parse("Good"), .good)
        XCTAssertEqual(SystemBatteryHealth.parse("Fair"), .fair)
        XCTAssertEqual(SystemBatteryHealth.parse("Poor"), .poor)
        XCTAssertNil(SystemBatteryHealth.parse("100"))
        XCTAssertNil(SystemBatteryHealth.parse(nil))
        let mock = MockBatteryReader(scenario: .charging).snapshot()
        XCTAssertEqual(mock.systemHealth, .good)
        XCTAssertEqual(mock.details?.estimatedCapacityHealth?.value, 80)
        XCTAssertNil(BatterySnapshot(sampledAt: Date(), source: .mock, presence: .absent,
                                     systemHealth: .good).systemHealth)
    }
    func testLogOmitsTelemetry() throws {
        let update = MonitorUpdate(reason: .startup, freshness: .fresh,
                                   snapshot: MockBatteryReader(scenario: .charging).snapshot())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(MonitorLogRecord(update: update))) as? [String: Any])
        XCTAssertEqual(json["event"] as? String, "startup")
        XCTAssertEqual(json["source"] as? String, "mock")
        XCTAssertNil(json["snapshot"])
        XCTAssertNil(json["chargePercent"])
        XCTAssertNil(json["model"])
    }
}

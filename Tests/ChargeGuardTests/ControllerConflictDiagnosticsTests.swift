import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardMonitoring
@testable import ChargeGuardHardware

final class ControllerConflictDiagnosticsTests: XCTestCase {
    private func host(_ version: String = "27.2.1", arch: Architecture = .arm64,
                      arm: Bool? = true, model: String? = "Mac14,10",
                      platform: Platform = .macOS) -> HostIdentity {
        .init(platform: platform, osVersion: version, osBuild: "26B131", model: model,
              processArchitecture: arch, arm64Available: arm, translated: false)
    }

    private func battery(_ power: PowerSource = .adapter, charging: Bool? = false,
                         percent: Double? = 80, presence: BatteryPresence = .present,
                         source: ReadingSource = .ioPowerSources,
                         adapter: AdapterConnection = .unknown) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: presence,
              powerSource: power, chargePercent: percent, isCharging: charging,
              adapterConnection: adapter)
    }

    private func report(_ h: HostIdentity = HostIdentity(platform: .macOS, osVersion: "27.2.1",
        osBuild: "26B131", model: "Mac14,10", processArchitecture: .arm64,
        arm64Available: true, translated: false),
        _ b: BatterySnapshot = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: 0),
            source: .ioPowerSources, presence: .present, powerSource: .adapter,
            chargePercent: 80, isCharging: false)) -> ControllerConflictReport {
        ControllerConflictDiagnostics.assess(host: h, snapshot: b)
    }

    func testDocumentedNativeChargeLimitPlatformGate() {
        XCTAssertEqual(report(host("26.4.0"), battery()).controllers[0].documentedPlatformGate, .met)
        XCTAssertEqual(report(host("27.2.1"), battery()).controllers[0].documentedPlatformGate, .met)
        XCTAssertEqual(report(host("26.3.9"), battery()).controllers[0].documentedPlatformGate, .notMet)
        XCTAssertEqual(report(host("27.2.1", arch: .x86_64, arm: false, model: "MacBookPro16,1"),
                              battery()).controllers[0].documentedPlatformGate, .notMet)
        XCTAssertEqual(report(host("27.2.1", arch: .unknown, arm: nil),
                              battery()).controllers[0].documentedPlatformGate, .unknown)
    }

    func testOptimizedChargingDocumentedOSGate() {
        let intel = host("15.7.0", arch: .x86_64, arm: false, model: "MacBookPro16,1")
        XCTAssertEqual(report(intel, battery()).controllers[1].documentedPlatformGate, .met)
        XCTAssertEqual(report(host("10.15.7"), battery()).controllers[1].documentedPlatformGate, .notMet)
        XCTAssertEqual(report(host("11.0.0"), battery()).controllers[1].documentedPlatformGate, .met)
    }

    func testIntelBatteryHealthManagementScopeIsNotAppliedToAppleSilicon() {
        let intel = host("10.15.5", arch: .x86_64, arm: false, model: "MacBookPro16,1")
        XCTAssertEqual(report(intel, battery()).controllers[2].documentedPlatformGate, .met)
        XCTAssertEqual(report(host("10.15.4", arch: .x86_64, arm: false), battery())
            .controllers[2].documentedPlatformGate, .notMet)
        XCTAssertEqual(report(host(), battery()).controllers[2].documentedPlatformGate, .unknown)
    }

    func testControllerStateIsNeverGuessedFromPlatformEligibility() {
        let r = report()
        XCTAssertEqual(r.controllers.map(\.source), ChargeControllerSource.allCases)
        XCTAssertTrue(r.controllers.allSatisfy { $0.active == nil })
        XCTAssertEqual(r.controllers[0].inspection, .notInspectable)
        XCTAssertEqual(r.controllers[1].inspection, .notInspectable)
        XCTAssertEqual(r.controllers[2].inspection, .notInspectable)
        XCTAssertEqual(r.controllers[3].inspection, .notInspected)
        XCTAssertEqual(r.controllers[3].documentedPlatformGate, .unknown)
    }

    func testExternalPowerPauseBelowFullIsAmbiguousNotAConflict() {
        let r = report(host(), battery(.adapter, charging: false, percent: 80, adapter: .connected))
        XCTAssertEqual(r.powerObservation, .externalPowerNotChargingBelowFull)
        XCTAssertTrue(r.conflicts.isEmpty)
    }

    func testExternalPowerPauseAtFullIsNotAConflict() {
        let r = report(host(), battery(.adapter, charging: false, percent: 100, adapter: .connected))
        XCTAssertEqual(r.powerObservation, .externalPowerNotChargingAtFull)
        XCTAssertTrue(r.conflicts.isEmpty)
    }

    func testExternalPowerChargingIsCoherent() {
        let r = report(host(), battery(.adapter, charging: true, percent: 55, adapter: .connected))
        XCTAssertEqual(r.powerObservation, .externalPowerCharging)
        XCTAssertTrue(r.conflicts.isEmpty)
    }

    func testBatteryDischargeIsCoherent() {
        let r = report(host(), battery(.battery, charging: false, percent: 55, adapter: .disconnected))
        XCTAssertEqual(r.powerObservation, .batteryDischarging)
        XCTAssertTrue(r.conflicts.isEmpty)
    }

    func testChargingWhileUsingBatteryPowerIsConflict() {
        let r = report(host(), battery(.battery, charging: true, percent: 55))
        XCTAssertEqual(r.powerObservation, .contradictory)
        XCTAssertEqual(r.conflicts.map(\.kind), [.chargingWhileUsingBatteryPower])
        XCTAssertTrue(r.conflicts.allSatisfy { $0.blocksControl && $0.severity == "warning" })
    }

    func testAdapterDisconnectedWhileUsingAdapterPowerIsConflict() {
        let r = report(host(), battery(.adapter, charging: true, percent: 55, adapter: .disconnected))
        XCTAssertEqual(r.powerObservation, .contradictory)
        XCTAssertEqual(r.conflicts.map(\.kind), [.adapterDisconnectedWhileUsingAdapterPower])
    }

    func testConnectedAdapterWithBatteryDischargeIsNotAutomaticallyConflict() {
        let r = report(host(), battery(.battery, charging: false, percent: 55, adapter: .connected))
        XCTAssertEqual(r.powerObservation, .batteryDischargingWithAdapterConnected)
        XCTAssertTrue(r.conflicts.isEmpty)
    }

    func testIncompleteTelemetryDoesNotCreateConflict() {
        let r = report(host(), battery(.unknown, charging: nil, percent: nil))
        XCTAssertEqual(r.powerObservation, .unknown)
        XCTAssertTrue(r.conflicts.isEmpty)
    }

    func testMockEvidenceNeverBecomesPhysicalConflictEvidence() {
        let r = report(host(), battery(.battery, charging: true, percent: 55, source: .mock))
        XCTAssertEqual(r.powerObservation, .simulated)
        XCTAssertTrue(r.conflicts.isEmpty)
        XCTAssertEqual(r.capabilities.first(where: { $0.capability == .readBattery })?.state, .simulated)
        XCTAssertFalse(r.physicalMachineVerified)
        XCTAssertFalse(r.executionAuthorized)
    }

    func testCapabilityEvidenceIsIndependentAndAllControlRemainsDenied() {
        let r = report(host(), battery(.adapter, charging: false, percent: 80))
        XCTAssertEqual(r.capabilities.map(\.capability), ChargeControlCapability.allCases)
        XCTAssertEqual(r.capabilities.first(where: { $0.capability == .readBattery })?.state, .observed)
        XCTAssertEqual(r.capabilities.first(where: { $0.capability == .inspectNativeChargeLimit })?.state, .notInspectable)
        XCTAssertEqual(r.capabilities.first(where: { $0.capability == .inspectThirdPartyController })?.state, .notInspected)
        for capability in [.setNativeChargeLimit, .inhibitCharging, .forceDischarge,
                           .switchAdapterSupply, .restoreOriginalSettings] as [ChargeControlCapability] {
            XCTAssertEqual(r.capabilities.first(where: { $0.capability == capability })?.state, .notImplemented)
        }
        XCTAssertTrue(r.capabilities.allSatisfy { !$0.controlAuthorized })
    }

    func testChangedHostInvalidatesDocumentedPlatformGates() {
        let r = ControllerConflictDiagnostics.assess(host: host(), snapshot: battery(),
                                                       identityConsistent: false)
        XCTAssertFalse(r.identityConsistent)
        XCTAssertTrue(r.controllers.allSatisfy { $0.documentedPlatformGate == .unknown })
        XCTAssertTrue(r.controllers.filter { $0.source != .thirdPartyController }
            .allSatisfy { $0.reason == .hostIdentityChanged })
    }

    func testInvalidVersionDoesNotPassPlatformGate() {
        let invalid = host("27.invalid.1")
        let r = report(invalid, battery())
        XCTAssertTrue(r.controllers.allSatisfy { $0.documentedPlatformGate == .unknown })
    }

    func testReportContainsNoProcessInventoryOrAuthorization() throws {
        let r = report()
        let data = try JSONEncoder().encode(r)
        let json = String(data: data, encoding: .utf8)!
        XCTAssertFalse(json.contains("processes"))
        XCTAssertFalse(json.contains("pid"))
        XCTAssertFalse(json.contains("serial"))
        XCTAssertFalse(json.contains("UUID"))
        XCTAssertFalse(r.physicalMachineVerified)
        XCTAssertFalse(r.executionAuthorized)
        XCTAssertTrue(r.capabilities.allSatisfy { !$0.controlAuthorized })
    }
}

import Foundation
import XCTest
import ChargeGuardCore

final class HardwareCompatibilityTests: XCTestCase {
    func host(_ version: String = "27.2.1", model: String? = "Mac14,10", build: String? = "26B131",
              arch: Architecture = .arm64, platform: Platform = .macOS, translated: Bool? = false,
              arm: Bool? = true) -> HostIdentity {
        .init(platform: platform, osVersion: version, osBuild: build, model: model,
              processArchitecture: arch, arm64Available: arm, translated: translated)
    }
    func battery(_ presence: BatteryPresence = .present, source: ReadingSource = .ioPowerSources,
                 soc: Double? = 80, power: PowerSource = .adapter, charging: Bool? = false) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: presence,
              powerSource: power, chargePercent: soc, isCharging: charging)
    }
    func report(_ h: HostIdentity, _ b: BatterySnapshot) -> HardwareCompatibilityReport {
        let r = CompatibilityMatrix.evaluate(host: h, snapshot: b)
        XCTAssertFalse(r.executionAuthorized)
        XCTAssertFalse(r.physicalMachineVerified)
        XCTAssertEqual(r.capabilities.map(\.capability), Capability.allCases)
        XCTAssertTrue(r.capabilities.allSatisfy { !$0.controlAuthorized && !$0.physicallyVerified })
        XCTAssertTrue(r.capabilities.filter { $0.capability != .readBattery }.allSatisfy { $0.evidence != .observed })
        return r
    }
    func testAppleSiliconVersionBoundary() {
        for (version, expected) in [("26.3.9", BackendCandidate.appleSiliconLegacyResearch),
                                    ("26.4.0", .appleSiliconNativeLimitResearch),
                                    ("27.2.1", .appleSiliconNativeLimitResearch),
                                    ("12.7.6", .readOnly)] {
            let r = report(host(version), battery())
            XCTAssertEqual(r.candidate, expected)
            XCTAssertEqual(r.environment, .batteryPresentUnverified)
        }
    }
    func testIntelDoesNotInheritNativeAppleSiliconFeature() {
        let r = report(host(model: "MacBookPro16,1", arch: .x86_64, arm: false), battery())
        XCTAssertEqual(r.candidate, .intelSMCResearch)
        XCTAssertEqual(r.identity?.architecture, .x86_64)
    }
    func testRosettaUsesHardwareArchitecture() {
        let r = report(host(arch: .x86_64, translated: true), battery())
        XCTAssertEqual(r.identity?.architecture, .arm64)
        XCTAssertEqual(r.candidate, .appleSiliconNativeLimitResearch)
    }
    func testVirtualModelNeverSelectsControlResearch() {
        let r = report(host(model: "VirtualMac2,1"), battery())
        XCTAssertEqual(r.environment, .knownVirtualModel)
        XCTAssertEqual(r.candidate, .readOnly)
        XCTAssertEqual(r.capabilities.first?.evidence, .observed)
    }
    func testDesktopAbsentAndContradictoryBattery() {
        let r = report(host(model: "MacPro6,1", arch: .x86_64, arm: false), battery(.absent))
        XCTAssertEqual(r.environment, .knownDesktopModel)
        XCTAssertTrue(r.capabilities.allSatisfy { $0.evidence == .unsupported })
        let conflict = report(host(model: "iMac20,1", arch: .x86_64, arm: false), battery())
        XCTAssertEqual(conflict.reason, .conflictingEvidence)
        XCTAssertEqual(conflict.candidate, .readOnly)
        XCTAssertTrue(conflict.capabilities.allSatisfy { $0.evidence == .unknown })
    }
    func testUnknownModelBatteryAbsenceAndUnknownPresence() {
        XCTAssertEqual(report(host(), battery(.absent)).environment, .batteryAbsent)
        XCTAssertEqual(report(host(), battery(.unknown)).reason, .unknownBattery)
        XCTAssertEqual(report(host(model: nil), battery()).reason, .identityIncomplete)
    }
    func testMissingAndInvalidIdentityNeverSelectResearch() {
        for h in [host(build: nil), host("27"), host("27.02.1"), host("27.-1.1"),
                  host(model: "bad model"), host(arch: .x86_64, translated: nil, arm: nil),
                  host(translated: true)] {
            let r = report(h, battery())
            XCTAssertNil(r.identity)
            XCTAssertEqual(r.candidate, .readOnly)
        }
    }
    func testIncompleteAndContradictoryTelemetry() {
        for b in [battery(soc: nil), battery(soc: .nan), battery(power: .unknown),
                  battery(charging: nil), battery(power: .battery, charging: true)] {
            XCTAssertEqual(report(host(), b).reason, .incompleteTelemetry)
        }
    }
    func testMockDoesNotBindHostIdentity() {
        let r = report(host(), battery(source: .mock))
        XCTAssertEqual(r.candidate, .mock)
        XCTAssertNil(r.identity)
        XCTAssertTrue(r.capabilities.allSatisfy { $0.identity == nil })
        XCTAssertEqual(r.capabilities.first?.evidence, .simulated)
    }
    func testUnsupportedPlatformOrSource() {
        for r in [report(host(platform: .unsupported), battery()), report(host(), battery(source: .unsupported))] {
            XCTAssertEqual(r.candidate, .readOnly)
            XCTAssertTrue(r.capabilities.allSatisfy { $0.evidence == .unsupported })
        }
    }
    func testBindingChangesWithModelBuildVersionAndArchitecture() throws {
        let base = try XCTUnwrap(report(host(), battery()).identity)
        for h in [host(model: "Mac14,9"), host(build: "26B132"), host("27.2.2"),
                  host(arch: .x86_64, arm: false)] {
            XCTAssertNotEqual(base, report(h, battery()).identity)
        }
        XCTAssertEqual(report(host(), battery()).capabilities.first?.identity, base)
    }
}

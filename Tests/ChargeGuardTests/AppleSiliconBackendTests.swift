import Foundation
import XCTest
import ChargeGuardCore
@testable import ChargeGuardHardware

final class AppleSiliconBackendTests: XCTestCase {
    struct Reader: BatteryReading {
        let value: BatterySnapshot
        func snapshot() -> BatterySnapshot { value }
    }
    func host(_ version: String = "27.2.1", model: String? = "Mac14,10",
              build: String? = "26B131", architecture: Architecture = .arm64,
              arm: Bool? = true, translated: Bool? = false) -> HostIdentity {
        .init(platform: .macOS, osVersion: version, osBuild: build, model: model,
              processArchitecture: architecture, arm64Available: arm, translated: translated)
    }
    func battery(_ presence: BatteryPresence = .present, source: ReadingSource = .ioPowerSources,
                 soc: Double? = 80) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source,
              presence: presence, powerSource: .adapter, chargePercent: soc, isCharging: false)
    }
    func assessment(_ h: HostIdentity, _ b: BatterySnapshot) -> AppleSiliconAssessment {
        let result = AppleSiliconCapabilities.assess(host: h, snapshot: b, hostAfterRead: h)
        XCTAssertFalse(result.executionAuthorized)
        XCTAssertFalse(result.physicalMachineVerified)
        XCTAssertFalse(result.nativeLimitReadAvailable)
        XCTAssertFalse(result.nativeLimitWriteAvailable)
        XCTAssertFalse(result.smcKeyReadAvailable)
        XCTAssertNil(result.nativeLimitPercent)
        XCTAssertNil(result.firmwareVersion)
        return result
    }
    func testNativeAndLegacyResearchBoundary() {
        for (version, expected) in [("13.0.0", AppleSiliconProfile.legacySMCResearch),
                                    ("26.3.9", .legacySMCResearch), ("26.4.0", .nativeLimitResearch),
                                    ("27.2.1", .nativeLimitResearch), ("12.7.6", .readOnlyFallback)] {
            XCTAssertEqual(assessment(host(version), battery()).profile, expected)
        }
    }
    func testWrongArchitectureAndRosetta() {
        XCTAssertEqual(assessment(host(model: "MacBookPro16,1", architecture: .x86_64, arm: false),
                                  battery()).reason, .wrongArchitecture)
        XCTAssertEqual(assessment(host(architecture: .x86_64, translated: true), battery()).profile,
                       .nativeLimitResearch)
    }
    func testUnknownBatteryDesktopAndVirtualFallback() {
        for (h, b) in [(host(), battery(.absent)), (host(), battery(.unknown)),
                       (host(), battery(soc: nil)), (host(model: "VirtualMac2,1"), battery()),
                       (host(model: "Macmini9,1"), battery()), (host(build: nil), battery())] {
            XCTAssertEqual(assessment(h, b).profile, .readOnlyFallback)
        }
    }
    func testMockSourceCannotSelectNativeResearch() {
        XCTAssertEqual(assessment(host(), battery(source: .mock)).reason, .simulatedSource)
    }
    func testChangedHostSkipsDiscovery() throws {
        let initial = host()
        let changed = host(build: "26B132")
        var reads = 0
        var discoveries = 0
        var backend = AppleSiliconBackend(reader: Reader(value: battery()), hostReader: {
            reads += 1
            return reads == 1 ? initial : changed
        }, smcDiscovery: {
            discoveries += 1
            return SMCReadOnlyClient.fixture()
        })
        let report = try backend.diagnose(now: 1)
        XCTAssertEqual(report.assessment.reason, .identityChanged)
        XCTAssertEqual(report.assessment.profile, .readOnlyFallback)
        XCTAssertEqual(discoveries, 0)
        XCTAssertNil(report.smc)
    }
    func testCandidateOnlyIncludesRegistryDiscovery() throws {
        let h = host()
        let fixture = SMCDiagnosticReport(source: .registryDiscovery, service: .present,
            readings: SMCKeyDescriptor.allCases.map {
                .init(key: $0, status: .nativeReadNotImplemented, candidateCelsius: nil)
            })
        var calls = 0
        var backend = AppleSiliconBackend(reader: Reader(value: battery()), hostReader: { h },
                                          smcDiscovery: { calls += 1; return fixture })
        let report = try backend.diagnose(now: 0)
        XCTAssertEqual(report.assessment.profile, .nativeLimitResearch)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(report.smc?.service, .present)
        XCTAssertFalse(report.executionAuthorized)
        XCTAssertEqual(report.readback.chargingPermission, .unknown)
        XCTAssertEqual(report.readback.supplyMode, .unknown)
        XCTAssertNil(report.readback.appliedRequestID)
        XCTAssertNil(report.readback.revision)
        XCTAssertFalse(report.assessment.nativeLimitReadAvailable)
        XCTAssertTrue(report.smc?.readings.allSatisfy { $0.candidateCelsius == nil && !$0.usableForPolicy } == true)
    }
    func testSimulatedSMCReportNotAttachedAsNativeEvidence() throws {
        let h = host()
        var backend = AppleSiliconBackend(reader: Reader(value: battery()), hostReader: { h },
                                          smcDiscovery: { SMCReadOnlyClient.fixture() })
        XCTAssertNil(try backend.diagnose(now: 0).smc)
    }
    func testAllControlCommandsDeniedAndClockValidated() throws {
        let h = host()
        var backend = AppleSiliconBackend(reader: Reader(value: battery()), hostReader: { h },
                                          smcDiscovery: { SMCReadOnlyClient.fixture() })
        for command in [HardwareCommand.allowCharging, .inhibitCharging, .forceDischarge, .restoreAdapter, .restoreSystem] {
            XCTAssertThrowsError(try backend.execute(.init(command: command), now: 0)) {
                XCTAssertEqual($0 as? HardwareError, .controlUnavailable)
            }
        }
        _ = try backend.readback(now: 2)
        XCTAssertThrowsError(try backend.diagnose(now: 1))
        XCTAssertThrowsError(try backend.diagnose(now: .nan))
    }
}

import Foundation
import XCTest
import ChargeGuardCore
@testable import ChargeGuardHardware

final class IntelBackendTests: XCTestCase {
    struct Reader: BatteryReading {
        let value: BatterySnapshot
        func snapshot() -> BatterySnapshot { value }
    }
    func host(_ model: String? = "MacBookPro16,1", version: String = "15.7.0",
              build: String? = "24G1", arch: Architecture = .x86_64,
              arm: Bool? = false, translated: Bool? = false) -> HostIdentity {
        .init(platform: .macOS, osVersion: version, osBuild: build, model: model,
              processArchitecture: arch, arm64Available: arm, translated: translated)
    }
    func battery(_ presence: BatteryPresence = .present, source: ReadingSource = .ioPowerSources,
                 soc: Double? = 80) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: presence,
              powerSource: .adapter, chargePercent: soc, isCharging: false)
    }
    func assess(_ h: HostIdentity, _ b: BatterySnapshot) -> IntelAssessment {
        let a = IntelCapabilities.assess(host: h, snapshot: b, hostAfterRead: h)
        XCTAssertNil(a.actualT2Present)
        XCTAssertNil(a.firmwareVersion)
        XCTAssertFalse(a.smcKeyReadAvailable)
        XCTAssertFalse(a.smcWriteAvailable)
        XCTAssertFalse(a.physicalMachineVerified)
        XCTAssertFalse(a.executionAuthorized)
        return a
    }
    func testExactT2ModelCatalog() {
        for model in ["MacBookPro15,1", "MacBookPro15,2", "MacBookPro15,3", "MacBookPro15,4",
                      "MacBookPro16,1", "MacBookPro16,2", "MacBookPro16,3", "MacBookPro16,4",
                      "MacBookAir8,1", "MacBookAir8,2", "MacBookAir9,1"] {
            let a = assess(host(model), battery())
            XCTAssertEqual(a.profile, .t2SMCResearch)
            XCTAssertEqual(a.chipModelEvidence, .t2Expected)
        }
    }
    func testSelectedNonT2Models() {
        for model in ["MacBookPro13,1", "MacBookPro13,2", "MacBookPro13,3",
                      "MacBookPro14,1", "MacBookPro14,2", "MacBookPro14,3"] {
            let a = assess(host(model, version: "13.7.0"), battery())
            XCTAssertEqual(a.profile, .nonT2SMCResearch)
            XCTAssertEqual(a.chipModelEvidence, .nonT2Expected)
        }
    }
    func testUnknownModelNeverInferredByPrefixOrGeneration() {
        for model in ["MacBookPro16,5", "MacBookPro15,10", "MacBookPro17,1", "MacBookAir7,2", "Mac14,10"] {
            let a = assess(host(model), battery())
            XCTAssertEqual(a.reason, .unknownModel)
            XCTAssertEqual(a.profile, .readOnlyFallback)
            XCTAssertEqual(a.chipModelEvidence, .unknown)
        }
    }
    func testRosettaAndARMExcludedEvenWithIntelModelString() {
        XCTAssertEqual(assess(host(arch: .x86_64, arm: true, translated: true), battery()).reason, .wrongArchitecture)
        XCTAssertEqual(assess(host(arch: .arm64, arm: true), battery()).reason, .wrongArchitecture)
        XCTAssertEqual(assess(host(arm: nil, translated: nil), battery()).profile, .readOnlyFallback)
    }
    func testDesktopVirtualMissingAndUnsupportedFallback() {
        for (h, b) in [(host("MacPro6,1"), battery(.absent)),
                       (host("iMac20,1"), battery()), (host("VirtualMac2,1"), battery()),
                       (host(), battery(.absent)), (host(), battery(.unknown)),
                       (host(), battery(soc: nil)), (host(build: nil), battery()),
                       (host(version: "12.7.6"), battery()), (host(), battery(source: .unsupported))] {
            XCTAssertEqual(assess(h, b).profile, .readOnlyFallback)
        }
        XCTAssertEqual(assess(host(), battery(source: .mock)).reason, .simulatedSource)
    }
    func testChangedIdentitySkipsDiscovery() throws {
        let original = host()
        let changed = host(build: "24G2")
        var count = 0
        var discoveries = 0
        var backend = IntelBackend(reader: Reader(value: battery()), hostReader: {
            count += 1
            return count == 1 ? original : changed
        }, smcDiscovery: { discoveries += 1; return SMCReadOnlyClient.fixture() })
        let report = try backend.diagnose(now: 0)
        XCTAssertEqual(report.assessment.reason, .identityChanged)
        XCTAssertNil(report.smc)
        XCTAssertEqual(discoveries, 0)
    }
    func testRegistryDiscoveryNeverPromotesControl() throws {
        let h = host()
        let fixture = SMCDiagnosticReport(source: .registryDiscovery, service: .present,
            readings: SMCKeyDescriptor.allCases.map {
                .init(key: $0, status: .nativeReadNotImplemented, candidateCelsius: nil)
            })
        var backend = IntelBackend(reader: Reader(value: battery()), hostReader: { h },
                                   smcDiscovery: { fixture })
        let r = try backend.diagnose(now: 0)
        XCTAssertEqual(r.assessment.profile, .t2SMCResearch)
        XCTAssertEqual(r.smc?.service, .present)
        XCTAssertNil(r.assessment.actualT2Present)
        XCTAssertFalse(r.executionAuthorized)
        XCTAssertEqual(r.readback.chargingPermission, .unknown)
        XCTAssertEqual(r.readback.supplyMode, .unknown)
        XCTAssertNil(r.readback.appliedRequestID)
        XCTAssertNil(r.readback.revision)
    }
    func testSimulatedSMCNotAttachedAndUnknownSkipsDiscovery() throws {
        let h = host()
        var b = IntelBackend(reader: Reader(value: battery()), hostReader: { h },
                             smcDiscovery: { SMCReadOnlyClient.fixture() })
        XCTAssertNil(try b.diagnose(now: 0).smc)
        let unknown = host("MacBookPro16,9")
        var calls = 0
        var other = IntelBackend(reader: Reader(value: battery()), hostReader: { unknown },
                                 smcDiscovery: { calls += 1; return SMCReadOnlyClient.fixture() })
        XCTAssertNil(try other.diagnose(now: 0).smc)
        XCTAssertEqual(calls, 0)
    }
    func testAllCommandsDeniedAndClockRegression() throws {
        let h = host()
        var b = IntelBackend(reader: Reader(value: battery()), hostReader: { h },
                             smcDiscovery: { SMCReadOnlyClient.fixture() })
        for command in [HardwareCommand.allowCharging, .inhibitCharging, .forceDischarge, .restoreAdapter, .restoreSystem] {
            XCTAssertThrowsError(try b.execute(.init(command: command), now: 0)) {
                XCTAssertEqual($0 as? HardwareError, .controlUnavailable)
            }
        }
        _ = try b.readback(now: 2)
        XCTAssertThrowsError(try b.diagnose(now: 1))
        XCTAssertThrowsError(try b.diagnose(now: .nan))
    }
}

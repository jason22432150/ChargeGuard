import Foundation
import XCTest
import ChargeGuardCore
@testable import ChargeGuardHardware

final class HardwareAcceptanceTests: XCTestCase {
    final class Reader: BatteryReading {
        let value: BatterySnapshot
        var calls = 0
        init(_ value: BatterySnapshot) { self.value = value }
        func snapshot() -> BatterySnapshot { calls += 1; return value }
    }
    func host(_ model: String = "Mac14,10", version: String = "27.2.1",
              build: String = "26B131", arch: Architecture = .arm64,
              arm: Bool? = true, translated: Bool? = false) -> HostIdentity {
        .init(platform: .macOS, osVersion: version, osBuild: build, model: model,
              processArchitecture: arch, arm64Available: arm, translated: translated)
    }
    func battery(_ presence: BatteryPresence = .present, source: ReadingSource = .ioPowerSources) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: presence,
              powerSource: .adapter, chargePercent: 80, isCharging: false)
    }
    func registry() -> SMCDiagnosticReport {
        .init(source: .registryDiscovery, service: .present, readings: SMCKeyDescriptor.allCases.map {
            .init(key: $0, status: .nativeReadNotImplemented, candidateCelsius: nil)
        })
    }
    func assertBlocked(_ r: HardwareAcceptanceReport) {
        XCTAssertFalse(r.executionAuthorized)
        XCTAssertFalse(r.physicalMachineVerified)
        XCTAssertFalse(r.nativeControlImplemented)
        XCTAssertEqual(r.blockers, PhysicalControlBlocker.allCases)
        XCTAssertEqual(r.blockers.count, 9)
        XCTAssertFalse(r.compatibility.executionAuthorized)
        XCTAssertTrue(r.compatibility.capabilities.allSatisfy { !$0.controlAuthorized && !$0.physicallyVerified })
    }
    func testAppleSiliconUsesSingleSnapshotAndSelectedAssessment() {
        let h = host()
        let reader = Reader(battery())
        var calls = 0
        let r = HardwareAcceptance.collect(reader: reader, hostReader: { h }, smcDiscovery: {
            calls += 1; return self.registry()
        })
        XCTAssertEqual(reader.calls, 1)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(r.profile, .appleSiliconNativeResearch)
        XCTAssertEqual(r.appleSilicon?.profile, .nativeLimitResearch)
        XCTAssertNil(r.intel)
        XCTAssertEqual(r.diagnostic.snapshot.sampledAt, r.compatibility.sampledAt)
        XCTAssertEqual(r.smc?.service, .present)
        assertBlocked(r)
    }
    func testLegacyAndRosettaRoutes() {
        for (h, expected) in [(host(version: "26.3.0"), AcceptanceProfile.appleSiliconLegacyResearch),
                              (host(arch: .x86_64, translated: true), .appleSiliconNativeResearch)] {
            let r = HardwareAcceptance.collect(reader: Reader(battery()), hostReader: { h }, smcDiscovery: registry)
            XCTAssertEqual(r.profile, expected)
            XCTAssertNil(r.intel)
            assertBlocked(r)
        }
    }
    func testIntelExactCatalogRoutes() {
        for (model, expected) in [("MacBookPro16,1", AcceptanceProfile.intelT2Research),
                                  ("MacBookPro14,1", .intelNonT2Research),
                                  ("MacBookPro16,9", .readOnlyFallback)] {
            let h = host(model, version: "15.7.0", arch: .x86_64, arm: false)
            let r = HardwareAcceptance.collect(reader: Reader(battery()), hostReader: { h }, smcDiscovery: registry)
            XCTAssertEqual(r.profile, expected)
            XCTAssertNotNil(r.intel)
            XCTAssertNil(r.appleSilicon)
            assertBlocked(r)
        }
    }
    func testFallbackDoesNotProbeSMC() {
        for (h, b) in [(host("VirtualMac2,1"), battery()), (host(), battery(.absent)),
                       (host("Macmini9,1"), battery()), (host(), battery(.unknown))] {
            var calls = 0
            let r = HardwareAcceptance.collect(reader: Reader(b), hostReader: { h }, smcDiscovery: {
                calls += 1; return self.registry()
            })
            XCTAssertEqual(r.profile, .readOnlyFallback)
            XCTAssertNil(r.smc)
            XCTAssertEqual(calls, 0)
            assertBlocked(r)
        }
    }
    func testMockEvidenceNeverSelectsArchitectureProfile() {
        let r = HardwareAcceptance.collect(reader: Reader(battery(source: .mock)), hostReader: { self.host() },
                                            smcDiscovery: { XCTFail("Mock must not probe"); return self.registry() })
        XCTAssertEqual(r.reason, .simulatedSource)
        XCTAssertEqual(r.profile, .readOnlyFallback)
        XCTAssertNil(r.appleSilicon)
        XCTAssertNil(r.intel)
        XCTAssertNil(r.compatibility.identity)
        assertBlocked(r)
    }
    func testChangedIdentityBeforeOrAfterDiscoveryDiscardsCandidate() {
        for changedAt in [2, 3] {
            var hostCalls = 0
            var smcCalls = 0
            let r = HardwareAcceptance.collect(reader: Reader(battery()), hostReader: {
                hostCalls += 1
                return self.host(build: hostCalls >= changedAt ? "26B132" : "26B131")
            }, smcDiscovery: { smcCalls += 1; return self.registry() })
            XCTAssertEqual(r.reason, .identityChanged)
            XCTAssertFalse(r.identityConsistent)
            XCTAssertEqual(r.profile, .readOnlyFallback)
            XCTAssertNil(r.appleSilicon)
            XCTAssertNil(r.intel)
            XCTAssertNil(r.smc)
            XCTAssertEqual(smcCalls, changedAt == 2 ? 0 : 1)
            assertBlocked(r)
        }
    }
    func testSimulatedSMCReportIsNotNativeEvidence() {
        let r = HardwareAcceptance.collect(reader: Reader(battery()), hostReader: { self.host() },
                                            smcDiscovery: { SMCReadOnlyClient.fixture() })
        XCTAssertEqual(r.profile, .appleSiliconNativeResearch)
        XCTAssertNil(r.smc)
        assertBlocked(r)
    }
    func testProductionResolverStillRejectsEveryControlCommand() throws {
        let r = HardwareAcceptance.collect(reader: Reader(battery()), hostReader: { self.host() }, smcDiscovery: registry)
        var backend = BackendResolver.production(for: r.compatibility, reader: Reader(battery()))
        for command in [HardwareCommand.allowCharging, .inhibitCharging, .forceDischarge, .restoreAdapter, .restoreSystem] {
            XCTAssertThrowsError(try backend.execute(.init(command: command), now: 0)) {
                XCTAssertEqual($0 as? HardwareError, .controlUnavailable)
            }
        }
        assertBlocked(r)
    }
}

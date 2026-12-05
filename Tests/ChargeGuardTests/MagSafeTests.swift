import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHardware

final class MagSafeTests: XCTestCase {
    func host(_ model: String, arch: Architecture = .arm64, version: String = "27.2.1") -> HostIdentity {
        .init(platform: .macOS, osVersion: version, osBuild: "26B131", model: model,
              processArchitecture: arch, arm64Available: arch == .arm64, translated: false)
    }
    func battery(_ soc: Double = 80, source: ReadingSource = .ioPowerSources,
                 charging: Bool = false, connection: AdapterConnection = .unknown,
                 power: PowerSource = .adapter, presence: BatteryPresence = .present) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: presence,
              powerSource: power, chargePercent: soc, isCharging: charging, adapterConnection: connection)
    }
    func assess(_ h: HostIdentity, _ b: BatterySnapshot? = nil) -> MagSafeDiagnosticReport {
        MagSafeDiagnostics.assess(host: h, snapshot: b ?? battery(), hostAfterRead: h)
    }
    func testExactCatalogIsPortEvidenceOnly() throws {
        for (h, expected) in [(host("Mac14,5"), MagSafeModelEvidence.magSafe3Candidate),
                              (host("MacBookPro18,3"), .magSafe3Candidate),
                              (host("Mac14,2"), .magSafe3Candidate),
                              (host("MacBookAir7,2", arch: .x86_64), .magSafe2Candidate),
                              (host("MacBookPro11,1", arch: .x86_64), .magSafe2Candidate),
                              (host("Mac14,7"), .usbCOnlyCatalog),
                              (host("MacBookPro16,1", arch: .x86_64), .usbCOnlyCatalog)] {
            let r = assess(h)
            XCTAssertEqual(r.modelEvidence, expected)
            XCTAssertNil(r.connectedCable)
            XCTAssertNil(r.observedLED)
            XCTAssertFalse(r.nativeLEDReadAvailable)
            XCTAssertFalse(r.nativeLEDWriteAvailable)
            XCTAssertFalse(r.physicalMachineVerified)
            XCTAssertFalse(r.executionAuthorized)
        }
    }
    func testUnknownWrongArchitectureAndBelowDeploymentStayFallback() {
        for h in [host("Mac14,99"), host("mac14,5"), host("Mac14,5", arch: .x86_64),
                  host("MacBookAir7,2", version: "12.7.6"), host("VirtualMac2,1"), host("MacPro6,1", arch: .x86_64)] {
            XCTAssertEqual(assess(h).modelEvidence, .unknown)
        }
    }
    func testIdentityChangeMockAndAbsentBatteryCannotQualify() {
        let h = host("Mac14,5")
        XCTAssertEqual(MagSafeDiagnostics.assess(host: h, snapshot: battery(),
            hostAfterRead: host("Mac14,6")).reason, .identityChanged)
        XCTAssertEqual(assess(h, battery(source: .mock)).reason, .simulatedSource)
        XCTAssertEqual(assess(h, battery(presence: .absent)).reason, .incompatibleHost)
        XCTAssertEqual(assess(h, battery(connection: .connected)).connectedCable, nil)
    }
    func preview(_ soc: Double = 80, cable: MagSafeFixtureCable = .magSafe3,
                 source: ReadingSource = .mock, charging: Bool = false,
                 freshness: Freshness = .fresh, sleeping: Bool = false, review: Bool = false,
                 thermal: Bool = false, thermalHold: Bool = false, enabled: Bool = true,
                 mode: MagSafePreviewMode = .greenAtOrAboveLimit, optIn: Bool = true,
                 connection: AdapterConnection = .connected, power: PowerSource = .adapter) throws -> MagSafePreviewReport {
        let settings = PolicySettings(enabled: enabled, limits: PolicySettings.defaults().limits,
            thermal: try .init(enabled: thermal))
        return MagSafePreview.evaluate(snapshot: battery(soc, source: source, charging: charging,
            connection: connection, power: power), freshness: freshness, settings: settings,
            mode: mode, cable: cable, sleeping: sleeping, reviewRequired: review,
            thermalHold: thermalHold, simulationAllowed: optIn)
    }
    func testGreenAtAndAboveLimitOnlyWhenNotCharging() throws {
        for soc in [80.0, 85, 100] {
            for cable in [MagSafeFixtureCable.magSafe2, .magSafe3] {
                let r = try preview(soc, cable: cable)
                XCTAssertEqual(r.desiredLED, .green)
                XCTAssertEqual(r.reason, .greenRequested)
                XCTAssertNil(r.observedLED)
                XCTAssertFalse(r.nativeWritePerformed)
                XCTAssertFalse(r.executionAuthorized)
            }
        }
        XCTAssertEqual(try preview(79.99).reason, .belowLimit)
        XCTAssertEqual(try preview(85, charging: true).reason, .charging)
    }
    func testUnknownOrUnsupportedCableDoesNotInferConnection() throws {
        for cable in [MagSafeFixtureCable.original, .unknown, .usbC, .disconnected] {
            XCTAssertEqual(try preview(cable: cable).desiredLED, .systemManaged)
        }
        XCTAssertEqual(try preview(connection: .unknown).reason, .unsafeOrUnknownState)
        XCTAssertEqual(try preview(power: .battery).reason, .unsafeOrUnknownState)
    }
    func testProtectionAndSleepAndStaleDataRestoreSystemPreference() throws {
        for r in try [preview(thermal: true), preview(thermalHold: true), preview(sleeping: true),
                      preview(review: true), preview(freshness: .stale), preview(.nan)] {
            XCTAssertEqual(r.desiredLED, .systemManaged)
            XCTAssertFalse(r.nativeWritePerformed)
        }
    }
    func testDefaultAndOptInAndRealSourceFailClosed() throws {
        for r in try [preview(enabled: false), preview(mode: .systemManaged), preview(optIn: false),
                      preview(source: .ioPowerSources)] {
            XCTAssertEqual(r.desiredLED, .systemManaged)
            XCTAssertFalse(r.executionAuthorized)
        }
        XCTAssertEqual(try preview(source: .ioPowerSources).reason, .foreignSource)
    }
    func testDisplayPreferenceDoesNotChangeChargingPolicy() throws {
        let settings = PolicySettings(enabled: true, limits: PolicySettings.defaults().limits)
        let snapshot = battery(85, source: .mock, connection: .connected)
        let input = PolicyInput(settings: settings, freshness: .fresh, snapshot: snapshot)
        let before = PolicyEngine.evaluate(input)
        _ = MagSafePreview.evaluate(snapshot: snapshot, freshness: .fresh, settings: settings,
            mode: .greenAtOrAboveLimit, cable: .magSafe3, simulationAllowed: true)
        XCTAssertEqual(PolicyEngine.evaluate(input), before)
        XCTAssertEqual(before.intent, .inhibitCharging)
        XCTAssertFalse(before.executionAuthorized)
    }
}

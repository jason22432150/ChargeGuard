import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardMonitoring
@testable import ChargeGuardHardware

final class FirmwareEvidenceTests: XCTestCase {
    private let appleSiliconFixture = """
    {
      "SPHardwareDataType": [{
        "_name": "hardware_overview",
        "machine_model": "Mac14,10",
        "boot_rom_version": "11881.140.96.0.0",
        "os_loader_version": "11881.140.96.0.0",
        "chip_type": "Apple M2 Max",
        "serial_number": "SERIAL-SECRET",
        "platform_UUID": "UUID-SECRET",
        "provisioning_UDID": "UDID-SECRET"
      }],
      "SPiBridgeDataType": []
    }
    """
    private func host(_ model: String? = "Mac14,10", version: String = "27.2.1",
                      build: String? = "26B131", arch: Architecture = .arm64,
                      arm: Bool? = true, translated: Bool? = false) -> HostIdentity {
        .init(platform: .macOS, osVersion: version, osBuild: build, model: model,
              processArchitecture: arch, arm64Available: arm, translated: translated)
    }
    private func reader(_ fixture: String) -> FirmwareEvidenceReader {
        FirmwareEvidenceReader(capture: { Data(fixture.utf8) })
    }

    func testAppleSiliconFirmwareIsAllowlistedAndBoundToModel() throws {
        let evidence = reader(appleSiliconFixture).read(expectedModel: "Mac14,10")
        XCTAssertEqual(evidence.status, .available)
        XCTAssertEqual(evidence.source, .systemProfiler)
        XCTAssertEqual(evidence.reportedModel, "Mac14,10")
        XCTAssertEqual(evidence.modelMatchesHost, true)
        XCTAssertEqual(evidence.firmwareVersion, "11881.140.96.0.0")
        XCTAssertEqual(evidence.firmwareField, .bootROMVersion)
        XCTAssertEqual(evidence.osLoaderVersion, "11881.140.96.0.0")
        XCTAssertEqual(evidence.chipType, "Apple M2 Max")
        XCTAssertEqual(evidence.iBridge.status, .notReported)
        let json = String(data: try JSONEncoder().encode(evidence), encoding: .utf8)!
        for secret in ["SERIAL-SECRET", "UUID-SECRET", "UDID-SECRET", "serial_number",
                       "platform_UUID", "provisioning_UDID"] {
            XCTAssertFalse(json.contains(secret))
        }
        XCTAssertFalse(evidence.physicalMachineVerified)
        XCTAssertFalse(evidence.executionAuthorized)
    }

    func testIntelIBridgeEvidenceIsNotPhysicalT2Attestation() throws {
        let fixture = """
        {
          "SPHardwareDataType": [{
            "_name": "hardware_overview",
            "machine_model": "MacBookPro16,1",
            "boot_rom_version": "2069.80.3.0.0",
            "os_loader_version": "540.120.3~22",
            "cpu_type": "Intel Core i9",
            "serial_number": "INTEL-SERIAL"
          }],
          "SPiBridgeDataType": [{
            "_name": "ibridge_overview",
            "ibridge_model_name": "Apple T2",
            "ibridge_build": "20P420",
            "ibridge_boot_uuid": "IBRIDGE-UUID-SECRET"
          }]
        }
        """
        let evidence = reader(fixture).read(expectedModel: "MacBookPro16,1")
        XCTAssertEqual(evidence.status, .available)
        XCTAssertEqual(evidence.iBridge.status, .observed)
        XCTAssertEqual(evidence.iBridge.modelName, "Apple T2")
        XCTAssertEqual(evidence.iBridge.build, "20P420")
        let report = FirmwareDiagnosticReport.collect(hostReader: { self.host("MacBookPro16,1",
            version: "15.7.0", build: "24G1", arch: .x86_64, arm: false) },
            firmwareReader: reader(fixture))
        XCTAssertEqual(report.intelModelEvidence, .t2Expected)
        XCTAssertNil(report.actualT2Present)
        let json = String(data: try JSONEncoder().encode(report), encoding: .utf8)!
        XCTAssertFalse(json.contains("INTEL-SERIAL"))
        XCTAssertFalse(json.contains("IBRIDGE-UUID-SECRET"))
    }

    func testMissingIBridgeDoesNotProveNonT2() {
        let fixture = """
        {"SPHardwareDataType":[{"_name":"hardware_overview","machine_model":"MacBookPro14,1","boot_rom_version":"123.4.5"}],
         "SPiBridgeDataType":[]}
        """
        let report = FirmwareDiagnosticReport.collect(hostReader: {
            self.host("MacBookPro14,1", version: "15.7.0", build: "24G1",
                      arch: .x86_64, arm: false)
        }, firmwareReader: reader(fixture))
        XCTAssertEqual(report.firmware.iBridge.status, .notReported)
        XCTAssertEqual(report.intelModelEvidence, .nonT2Expected)
        XCTAssertNil(report.actualT2Present)
    }

    func testModelMismatchDoesNotBindFirmware() {
        let evidence = reader(appleSiliconFixture).read(expectedModel: "Mac14,9")
        XCTAssertEqual(evidence.status, .identityMismatch)
        XCTAssertEqual(evidence.reportedModel, "Mac14,10")
        XCTAssertEqual(evidence.modelMatchesHost, false)
        XCTAssertNil(evidence.firmwareVersion)
        XCTAssertNil(evidence.osLoaderVersion)
        XCTAssertEqual(evidence.iBridge.status, .notInspected)
    }

    func testMissingHostModelIsIdentityIncomplete() {
        let evidence = reader(appleSiliconFixture).read(expectedModel: nil)
        XCTAssertEqual(evidence.status, .identityIncomplete)
        XCTAssertEqual(evidence.reportedModel, "Mac14,10")
        XCTAssertNil(evidence.modelMatchesHost)
        XCTAssertNil(evidence.firmwareVersion)
    }

    func testConflictingFirmwareFieldsAreRejected() {
        let fixture = """
        {"SPHardwareDataType":[{"_name":"hardware_overview","machine_model":"Mac14,10",
          "boot_rom_version":"1.2.3","system_firmware_version":"1.2.4"}]}
        """
        XCTAssertEqual(reader(fixture).read(expectedModel: "Mac14,10").status, .conflictingFirmwareFields)
    }

    func testInvalidOutputAndCaptureFailureRemainUnknown() {
        XCTAssertEqual(reader("{bad json").read(expectedModel: "Mac14,10").status, .invalidOutput)
        let failed = FirmwareEvidenceReader(capture: { throw NSError(domain: "fixture", code: 1) })
            .read(expectedModel: "Mac14,10")
        XCTAssertEqual(failed.status, .invalidOutput == .commandFailed ? .invalidOutput : .invalidOutput)
    }

    func testInvalidOptionalTypesAreRejected() {
        let fixture = """
        {"SPHardwareDataType":[{"_name":"hardware_overview","machine_model":"Mac14,10",
          "boot_rom_version":42}]}
        """
        XCTAssertEqual(reader(fixture).read(expectedModel: "Mac14,10").status, .invalidOutput)
    }

    func testHostIdentityChangeInvalidatesFirmwareBinding() throws {
        var calls = 0
        let report = FirmwareDiagnosticReport.collect(hostReader: {
            calls += 1
            return self.host(build: calls == 1 ? "26B131" : "26B132")
        }, firmwareReader: reader(appleSiliconFixture))
        XCTAssertFalse(report.identityConsistent)
        XCTAssertEqual(report.firmware.status, .identityChanged)
        XCTAssertNil(report.firmware.firmwareVersion)
        XCTAssertEqual(report.intelModelEvidence, .unknown)
        let json = String(data: try JSONEncoder().encode(report), encoding: .utf8)!
        XCTAssertFalse(json.contains("11881.140.96.0.0"))
    }

    func testNativeLimitIsNotInspectedAndAllAuthorityRemainsFalse() throws {
        let report = FirmwareDiagnosticReport.collect(hostReader: { self.host() },
                                                       firmwareReader: reader(appleSiliconFixture))
        XCTAssertEqual(report.nativeChargeLimitInspection, .notInspected)
        XCTAssertFalse(report.physicalMachineVerified)
        XCTAssertFalse(report.executionAuthorized)
        XCTAssertNil(report.actualT2Present)
        let json = String(data: try JSONEncoder().encode(report), encoding: .utf8)!
        XCTAssertFalse(json.contains("actualT2Present"))
        XCTAssertTrue(json.contains("notInspected"))
    }

    func testOversizedOutputIsRejected() {
        let data = Data(repeating: 65, count: 256 * 1024 + 1)
        let evidence = FirmwareEvidenceReader(capture: { data }).read(expectedModel: "Mac14,10")
        XCTAssertEqual(evidence.status, .invalidOutput)
    }
}

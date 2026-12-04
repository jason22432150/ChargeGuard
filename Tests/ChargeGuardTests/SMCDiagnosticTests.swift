import Foundation
import XCTest
import ChargeGuardHardware

final class SMCDiagnosticTests: XCTestCase {
    func decode(_ bytes: [UInt8], type: String = "sp78") -> SMCReading {
        SMCValueDecoder.decodeFixture(.value(.init(type: type, bytes: bytes)), key: .batteryTemperature0)
    }
    func testSignedFixedPoint() {
        XCTAssertEqual(decode([32, 128]).candidateCelsius, 32.5)
        XCTAssertEqual(decode([255, 128]).candidateCelsius, -0.5)
        XCTAssertEqual(decode([0, 0]).candidateCelsius, 0)
        XCTAssertEqual(decode([33, 64]).status, .decodedFixture)
    }
    func testFormatAndLengthFailClosed() {
        for type in ["flt ", "ui16", "SP78", "sp78 ", ""] {
            let r = decode([32, 128], type: type)
            XCTAssertEqual(r.status, .unsupportedFormat)
            XCTAssertNil(r.candidateCelsius)
        }
        for data: [UInt8] in [[], [32], [32, 128, 0], Array(repeating: 0, count: 33)] {
            XCTAssertEqual(decode(data).status, .invalidLength)
            XCTAssertNil(decode(data).candidateCelsius)
        }
    }
    func testPlausibilityBoundsNotThermalPolicy() {
        XCTAssertEqual(decode([236, 0]).candidateCelsius, -20)
        XCTAssertEqual(decode([100, 0]).candidateCelsius, 100)
        XCTAssertEqual(decode([235, 255]).status, .outsideDiagnosticRange)
        XCTAssertEqual(decode([100, 1]).status, .outsideDiagnosticRange)
        XCTAssertFalse(decode([40, 0]).usableForPolicy)
    }
    func testMissingAndTransportErrorsAreNotZero() {
        for (response, status) in [(SMCFixtureResponse.missing, SMCReadingStatus.missing),
                                   (.permissionDenied, .permissionDenied), (.transportFailure, .transportFailure)] {
            let r = SMCValueDecoder.decodeFixture(response, key: .batteryTemperature1)
            XCTAssertEqual(r.status, status)
            XCTAssertNil(r.candidateCelsius)
        }
    }
    func testCatalogBoundedAndDeterministic() throws {
        let a = SMCReadOnlyClient.fixture()
        let b = SMCReadOnlyClient.fixture()
        XCTAssertEqual(a.readings.map(\.key), SMCKeyDescriptor.allCases)
        XCTAssertEqual(a.readings.map { $0.key.rawValue }, ["TB0T", "TB1T", "TB2T"])
        XCTAssertEqual(a.readings[2].status, .missing)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try encoder.encode(a), try encoder.encode(b))
    }
    func testMockNeverProducesPhysicalEvidence() {
        let r = SMCReadOnlyClient.fixture()
        XCTAssertEqual(r.source, .mock)
        XCTAssertEqual(r.service, .simulated)
        XCTAssertFalse(r.nativeKeyReadAvailable)
        XCTAssertFalse(r.physicalMachineVerified)
        XCTAssertFalse(r.executionAuthorized)
        XCTAssertTrue(r.readings.allSatisfy { !$0.physicallyVerified && !$0.usableForPolicy })
    }
    func testSystemDiscoveryNeverFabricatesKeyValues() {
        let r = SMCReadOnlyClient.system()
        XCTAssertEqual(r.source, .registryDiscovery)
        XCTAssertNotEqual(r.service, .simulated)
        XCTAssertEqual(r.readings.count, 3)
        XCTAssertTrue(r.readings.allSatisfy { $0.status == .nativeReadNotImplemented && $0.candidateCelsius == nil })
        XCTAssertFalse(r.nativeKeyReadAvailable)
        XCTAssertFalse(r.executionAuthorized)
    }
}

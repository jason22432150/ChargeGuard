import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardIPC
import ChargeGuardHelperCore

final class IPCContractTests: XCTestCase {
    let id = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
    func raw(_ fields: String) -> Data {
        Data(("{\"requestID\":\"\(id.uuidString)\"," + fields + "}").utf8)
    }
    func assertRejected(_ data: Data, _ code: IPCErrorCode, correlated: Bool = true,
                        file: StaticString = #filePath, line: UInt = #line) {
        let response = HelperService(mode: .simulation).handle(data)
        XCTAssertFalse(response.ok, file: file, line: line)
        XCTAssertEqual(response.error, code, file: file, line: line)
        XCTAssertEqual(response.requestID, correlated ? id : nil, file: file, line: line)
        XCTAssertFalse(response.executionAuthorized, file: file, line: line)
        XCTAssertNil(response.report, file: file, line: line)
    }
    func testTypedRequestRoundTrip() throws {
        for command in IPCCommand.allCases {
            let request = try IPCRequest(requestID: id, command: command,
                scenario: command == .runScenario ? .sleepWake : nil)
            switch IPCRequestCodec.decode(try IPCRequestCodec.encode(request)) {
            case .request(let decoded): XCTAssertEqual(decoded, request)
            case .rejection: XCTFail("valid request rejected")
            }
        }
    }
    func testPayloadValidationAtConstruction() {
        XCTAssertThrowsError(try IPCRequest(command: .runScenario))
        XCTAssertThrowsError(try IPCRequest(command: .getStatus, scenario: .hysteresis))
    }
    func testEmptyMalformedAndOversized() {
        assertRejected(Data(), .emptyRequest, correlated: false)
        assertRejected(Data("not-json".utf8), .malformedRequest, correlated: false)
        assertRejected(Data("[]".utf8), .malformedRequest, correlated: false)
        assertRejected(Data(repeating: 32, count: IPCProtocol.maximumRequestBytes + 1), .requestTooLarge, correlated: false)
        assertRejected(Data(#"{"version":1,"requestID":"bad","command":"getStatus"}"#.utf8), .malformedRequest, correlated: false)
    }
    func testVersionAndCommandValidation() {
        assertRejected(raw(#""version":2,"command":"getStatus""#), .unsupportedVersion)
        assertRejected(raw(#""version":true,"command":"getStatus""#), .malformedRequest)
        assertRejected(raw(#""version":"1","command":"getStatus""#), .malformedRequest)
        assertRejected(raw(#""version":1,"command":"forceDischarge""#), .unknownCommand)
        assertRejected(raw(#""version":1,"command":"restoreSystem""#), .unknownCommand)
        assertRejected(raw(#""command":"getStatus""#), .malformedRequest)
    }
    func testUnknownFieldsAndWrongPayloadAreRejected() {
        for field in ["executionAuthorized", "uid", "teamID", "simulationAllowed", "shell", "smcKey", "snapshot"] {
            assertRejected(raw("\"version\":1,\"command\":\"getStatus\",\"\(field)\":true"), .invalidArguments)
        }
        assertRejected(raw(#""version":1,"command":"runScenario""#), .invalidArguments)
        assertRejected(raw(#""version":1,"command":"runScenario","scenario":null"#), .invalidArguments)
        assertRejected(raw(#""version":1,"command":"runScenario","scenario":"unknown""#), .invalidArguments)
        assertRejected(raw(#""version":1,"command":"getStatus","scenario":"hysteresis""#), .invalidArguments)
    }
    func testDefaultServiceOnlyReportsStatus() throws {
        let service = HelperService()
        for command in IPCCommand.allCases {
            let request = try IPCRequest(requestID: id, command: command,
                scenario: command == .runScenario ? .hysteresis : nil)
            let response = service.handle(request)
            XCTAssertFalse(response.executionAuthorized)
            if command == .getStatus {
                XCTAssertTrue(response.ok)
                XCTAssertEqual(response.status?.supportedCommands, [.getStatus])
                XCTAssertEqual(response.status?.peerAuthenticated, false)
                XCTAssertEqual(response.status?.hardwareControlAvailable, false)
            } else {
                XCTAssertEqual(response.error, .simulationDisabled)
                XCTAssertNil(response.snapshot)
                XCTAssertNil(response.report)
            }
        }
    }
    func testSimulationServiceNeverUsesLiveSnapshot() throws {
        let service = HelperService(mode: .simulation)
        let result = service.handle(try IPCRequest(requestID: id, command: .getMockSnapshot))
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.snapshot?.source, .mock)
        XCTAssertEqual(result.snapshot?.chargePercent, 80)
        XCTAssertFalse(result.executionAuthorized)
        XCTAssertEqual(result.requestID, id)
        XCTAssertNil(result.report)
    }
    func testScenarioParityAndReports() throws {
        XCTAssertEqual(IPCScenario.allCases.map(\.rawValue), SimulationScenario.allCases.map(\.rawValue))
        let service = HelperService(mode: .simulation)
        let list = service.handle(try IPCRequest(command: .listScenarios))
        XCTAssertEqual(list.scenarios, IPCScenario.allCases)
        for scenario in IPCScenario.allCases {
            let request = try IPCRequest(requestID: id, command: .runScenario, scenario: scenario)
            let response = service.handle(request)
            XCTAssertTrue(response.ok)
            XCTAssertTrue(response.report?.passed == true)
            XCTAssertFalse(response.executionAuthorized)
            XCTAssertEqual(response.report?.scenario.rawValue, scenario.rawValue)
            XCTAssertLessThanOrEqual(try response.encoded().count, IPCProtocol.maximumResponseBytes)
        }
    }
    func testWireResponseCorrelationAndPayloadIsolation() throws {
        let service = HelperService(mode: .simulation)
        let data = try service.reply(to: IPCRequestCodec.encode(IPCRequest(requestID: id, command: .getStatus)))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(value["requestID"] as? String, id.uuidString)
        XCTAssertEqual(value["version"] as? Int, 1)
        XCTAssertEqual(value["ok"] as? Bool, true)
        XCTAssertEqual(value["executionAuthorized"] as? Bool, false)
        XCTAssertNil(value["error"])
        XCTAssertNil(value["snapshot"])
        XCTAssertNil(value["report"])
        let rejected = try service.reply(to: raw(#""version":99,"command":"getStatus""#))
        let error = try XCTUnwrap(JSONSerialization.jsonObject(with: rejected) as? [String: Any])
        XCTAssertEqual(error["ok"] as? Bool, false)
        XCTAssertEqual(error["error"] as? String, "unsupportedVersion")
        XCTAssertEqual(error["requestID"] as? String, id.uuidString)
        XCTAssertNil(error["status"])
    }
    func testRequestSizeBoundary() throws {
        let data = try IPCRequestCodec.encode(IPCRequest(requestID: id, command: .getStatus))
        let padded = data + Data(repeating: 32, count: IPCProtocol.maximumRequestBytes - data.count)
        XCTAssertTrue(HelperService().handle(padded).ok)
        assertRejected(padded + Data([32]), .requestTooLarge, correlated: false)
    }
}

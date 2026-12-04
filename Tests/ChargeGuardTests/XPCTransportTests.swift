import Foundation
import XCTest
import ChargeGuardIPC
import ChargeGuardHelperCore
#if os(macOS)
import ChargeGuardXPC
#endif

final class XPCTransportTests: XCTestCase {
    let id = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
    func testDuplicateEscapedAndNestedRequestRejected() {
        let service = HelperService()
        for extra in [#","command":"getStatus""#, #","comm\u0061nd":"getStatus""#, #","nested":{"a":1}"#] {
            let data = Data(("{\"version\":1,\"requestID\":\"\(id.uuidString)\",\"command\":\"getStatus\"" + extra + "}").utf8)
            XCTAssertEqual(service.handle(data).error, .malformedRequest)
        }
        XCTAssertEqual(service.handle(Data([255])).error, .malformedRequest)
    }
    func testReplyValidationAllCommandsAndErrors() throws {
        let service = HelperService(mode: .simulation)
        for command in IPCCommand.allCases {
            let request = try IPCRequest(command: command, scenario: command == .runScenario ? .sleepWake : nil)
            try IPCReplyValidator.validate(service.handle(request).encoded(), for: request)
            try IPCReplyValidator.validate(IPCResponse.failure(.internalError, requestID: request.requestID).encoded(), for: request)
        }
    }
    func testReplyCorrelationAndAmbiguityRejected() throws {
        let request = try IPCRequest(requestID: id, command: .getStatus)
        let valid = try HelperService().handle(request).encoded()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        for (key, value) in [("version", 2 as Any), ("executionAuthorized", true), ("requestID", UUID().uuidString), ("ok", 1), ("error", "internalError")] {
            var altered = object
            altered[key] = value
            XCTAssertThrowsError(try IPCReplyValidator.validate(JSONSerialization.data(withJSONObject: altered), for: request))
        }
        let duplicate = Data(("{\"ok\":true," + String(decoding: valid.dropFirst(), as: UTF8.self)).utf8)
        XCTAssertThrowsError(try IPCReplyValidator.validate(duplicate, for: request))
        XCTAssertThrowsError(try IPCReplyValidator.validate(Data(repeating: 32, count: IPCProtocol.maximumResponseBytes + 1), for: request))
    }
    #if os(macOS)
    func testAnonymousRoundTrip() throws {
        let server = AnonymousXPCServer(mode: .simulation)
        defer { server.stop() }
        let request = try IPCRequest(command: .getStatus)
        let received = expectation(description: "XPC reply")
        AnonymousXPCClient.send(request, to: server.endpoint) { result in
            do {
                let data = try result.get()
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let status = try XCTUnwrap(json["status"] as? [String: Any])
                XCTAssertEqual(status["transport"] as? String, "anonymousXPC")
                XCTAssertEqual(status["peerAuthenticated"] as? Bool, false)
            } catch { XCTFail("\(error)") }
            received.fulfill()
        }
        wait(for: [received], timeout: 8)
    }
    func testAnonymousScenarioRoundTrip() throws {
        let server = AnonymousXPCServer(mode: .simulation)
        defer { server.stop() }
        let received = expectation(description: "scenario")
        AnonymousXPCClient.send(try IPCRequest(command: .runScenario, scenario: .sleepWake), to: server.endpoint) { result in
            do {
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: result.get()) as? [String: Any])
                let report = try XCTUnwrap(json["report"] as? [String: Any])
                XCTAssertEqual(report["passed"] as? Bool, true)
            } catch { XCTFail("\(error)") }
            received.fulfill()
        }
        wait(for: [received], timeout: 8)
    }
    func testTimeoutAndInvalidTimeout() throws {
        let server = AnonymousXPCServer(dropReplies: true)
        defer { server.stop() }
        let request = try IPCRequest(command: .getStatus)
        let timeout = expectation(description: "timeout")
        timeout.assertForOverFulfill = true
        AnonymousXPCClient.send(request, to: server.endpoint, timeout: 0.5) { result in
            if case .failure(let error) = result { XCTAssertEqual(error as? IPCTransportError, .timeout) }
            else { XCTFail("unexpected reply") }
            timeout.fulfill()
        }
        wait(for: [timeout], timeout: 5)
        let invalid = expectation(description: "invalid timeout")
        AnonymousXPCClient.send(request, to: server.endpoint, timeout: .nan) { result in
            if case .failure(let error) = result { XCTAssertEqual(error as? IPCTransportError, .invalidTimeout) }
            else { XCTFail("unexpected reply") }
            invalid.fulfill()
        }
        wait(for: [invalid], timeout: 1)
    }
    func testStoppedListenerFailsClosed() throws {
        let server = AnonymousXPCServer()
        let endpoint = server.endpoint
        server.stop()
        let received = expectation(description: "disconnected")
        AnonymousXPCClient.send(try IPCRequest(command: .getStatus), to: endpoint, timeout: 1) { result in
            if case .success = result { XCTFail("stopped service replied") }
            received.fulfill()
        }
        wait(for: [received], timeout: 5)
    }
    #endif
}

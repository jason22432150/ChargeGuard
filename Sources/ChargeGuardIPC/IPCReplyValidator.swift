import Foundation

public enum IPCTransportError: Error, Equatable, Sendable {
    case invalidReply, replyTooLarge, timeout, disconnected, invalidTimeout
}

// Validates envelope, correlation and command-specific payload boundary.
// Not a full typed decoder of every telemetry or scenario field.
public enum IPCReplyValidator {
    public static func validate(_ data: Data, for request: IPCRequest) throws {
        guard data.count <= IPCProtocol.maximumResponseBytes else { throw IPCTransportError.replyTooLarge }
        struct Header: Decodable {
            let version: Int
            let requestID: UUID
            let ok: Bool
            let executionAuthorized: Bool
        }
        guard StrictJSON.validate(data, maximumDepth: 16),
              let header = try? JSONDecoder().decode(Header.self, from: data),
              header.version == IPCProtocol.version, header.requestID == request.requestID,
              !header.executionAuthorized,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw IPCTransportError.invalidReply
        }
        let common: Set<String> = ["version", "requestID", "ok", "executionAuthorized"]
        let payload = Set(object.keys).subtracting(common)
        if !header.ok {
            guard payload == ["error"], let value = object["error"] as? String,
                  IPCErrorCode(rawValue: value) != nil else { throw IPCTransportError.invalidReply }
            return
        }
        switch request.command {
        case .getStatus:
            struct Status: Decodable {
                let protocolVersion: Int
                let mode: HelperMode
                let transport: String
                let hardwareControlAvailable: Bool
                let peerAuthenticated: Bool
                let supportedCommands: [IPCCommand]
            }
            struct Body: Decodable { let status: Status }
            guard payload == ["status"], let body = try? JSONDecoder().decode(Body.self, from: data),
                  body.status.protocolVersion == IPCProtocol.version,
                  ["inProcess", "anonymousXPC"].contains(body.status.transport),
                  !body.status.hardwareControlAvailable, !body.status.peerAuthenticated,
                  body.status.supportedCommands == (body.status.mode == .simulation ? IPCCommand.allCases : [.getStatus])
            else { throw IPCTransportError.invalidReply }
        case .getMockSnapshot:
            guard payload == ["snapshot"], let snapshot = object["snapshot"] as? [String: Any],
                  snapshot["source"] as? String == "mock" else { throw IPCTransportError.invalidReply }
        case .listScenarios:
            guard payload == ["scenarios"], let names = object["scenarios"] as? [String],
                  names == IPCScenario.allCases.map(\.rawValue) else { throw IPCTransportError.invalidReply }
        case .runScenario:
            struct Record: Decodable { let executionAuthorized: Bool }
            struct Report: Decodable {
                let schemaVersion: Int
                let scenario: IPCScenario
                let simulated: Bool
                let executionAuthorized: Bool
                let passed: Bool
                let violations: [String]
                let records: [Record]
            }
            struct Body: Decodable { let report: Report }
            guard payload == ["report"], let body = try? JSONDecoder().decode(Body.self, from: data),
                  body.report.schemaVersion == 1, body.report.scenario == request.scenario,
                  body.report.simulated, !body.report.executionAuthorized,
                  !body.report.records.isEmpty, body.report.records.allSatisfy({ !$0.executionAuthorized }),
                  body.report.passed == body.report.violations.isEmpty else { throw IPCTransportError.invalidReply }
        }
    }
}

import Foundation
import ChargeGuardCore

public enum IPCProtocol {
    public static let version = 1
    public static let maximumRequestBytes = 4096
    public static let maximumResponseBytes = 262144
}

// Closed, typed command set. No arbitrary settings, paths, shell, raw SMC
// values, caller supplied telemetry, permissions, or hardware write intents.
public enum IPCCommand: String, Codable, CaseIterable, Sendable {
    case getStatus, getMockSnapshot, listScenarios, runScenario
}

public enum IPCScenario: String, Codable, CaseIterable, Sendable {
    case hysteresis, dischargeRecovery, thermalConflict, recoveryTimeout, sleepWake, thermalEscalation
}

public enum IPCErrorCode: String, Codable, Error, Sendable {
    case emptyRequest, requestTooLarge, malformedRequest, unsupportedVersion
    case unknownCommand, invalidArguments, simulationDisabled, responseTooLarge, internalError
    case unauthorizedPeer, rateLimited, replayedRequest, sessionCapacityExceeded, securityClockFault
}

public struct IPCRequest: Encodable, Equatable, Sendable {
    public let version: Int
    public let requestID: UUID
    public let command: IPCCommand
    public let scenario: IPCScenario?

    public init(requestID: UUID = UUID(), command: IPCCommand, scenario: IPCScenario? = nil) throws {
        guard (command == .runScenario) == (scenario != nil) else { throw IPCErrorCode.invalidArguments }
        version = IPCProtocol.version
        self.requestID = requestID
        self.command = command
        self.scenario = scenario
    }
}

public enum IPCDecodeResult: Sendable {
    case request(IPCRequest)
    case rejection(IPCErrorCode, requestID: UUID?)
}

public enum IPCRequestCodec {
    // Reject ambiguous keys and nested input before Foundation decoding.
    // No payload field is ever accepted as identity or authorization evidence.
    public static func decode(_ data: Data) -> IPCDecodeResult {
        guard !data.isEmpty else { return .rejection(.emptyRequest, requestID: nil) }
        guard data.count <= IPCProtocol.maximumRequestBytes else {
            return .rejection(.requestTooLarge, requestID: nil)
        }
        guard StrictJSON.validate(data, maximumDepth: 1),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any],
              let idText = object["requestID"] as? String,
              let id = UUID(uuidString: idText), idText.count == 36 else {
            return .rejection(.malformedRequest, requestID: nil)
        }
        let allowed: Set<String> = ["version", "requestID", "command", "scenario"]
        guard Set(object.keys).isSubset(of: allowed) else {
            return .rejection(.invalidArguments, requestID: id)
        }
        // Decode integer from JSONDecoder, not NSNumber coercion (true != 1).
        struct Header: Decodable { let version: Int; let command: String }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else {
            return .rejection(.malformedRequest, requestID: id)
        }
        guard header.version == IPCProtocol.version else {
            return .rejection(.unsupportedVersion, requestID: id)
        }
        guard let command = IPCCommand(rawValue: header.command) else {
            return .rejection(.unknownCommand, requestID: id)
        }
        var scenario: IPCScenario?
        if let raw = object["scenario"] {
            guard let name = raw as? String, let value = IPCScenario(rawValue: name) else {
                return .rejection(.invalidArguments, requestID: id)
            }
            scenario = value
        }
        do {
            return .request(try IPCRequest(requestID: id, command: command, scenario: scenario))
        } catch {
            return .rejection(.invalidArguments, requestID: id)
        }
    }

    public static func encode(_ request: IPCRequest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(request)
    }
}

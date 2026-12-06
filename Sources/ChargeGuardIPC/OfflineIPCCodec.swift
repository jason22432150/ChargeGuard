import Foundation
import CryptoKit

// Offline candidate protocol. Nothing here authenticates a peer, opens a
// session, dispatches a command, or grants native hardware authority.
public enum OfflineIPCVersion2 {
    public static let version = 2
    public static let maximumRequestBytes = 4096
    public static let maximumResponseBytes = 262144
    public static let maximumDepth = 4
    public static let maximumFields = 32
    public static let productionAvailable = false
    public static let executionAuthorized = false
}

public enum OfflineIPCError: Error, Equatable, Sendable {
    case empty, tooLarge, malformed, unsupportedVersion, invalidFields
    case invalidIdentifier, invalidNonce, invalidSequence, unknownCommand
    case unknownResult, correlationMismatch
}

public enum OfflineIPCCommand: Equatable, Sendable {
    case syntheticStatus
    case mockOperation(IPCScenario)
    case recoveryLookup(UUID)
}

public struct OfflineIPCRequest: Equatable, Sendable {
    public let requestID: UUID
    public let sessionID: UUID
    public let nonce: String
    public let sequence: UInt64
    public let command: OfflineIPCCommand
    public var executionAuthorized: Bool { false }

    public init(requestID: UUID, sessionID: UUID, nonce: String,
                sequence: UInt64, command: OfflineIPCCommand) throws {
        guard OfflineIPCCodec.validNonce(nonce) else { throw OfflineIPCError.invalidNonce }
        guard sequence > 0 else { throw OfflineIPCError.invalidSequence }
        self.requestID = requestID
        self.sessionID = sessionID
        self.nonce = nonce
        self.sequence = sequence
        self.command = command
    }

    // Stable binary encoding: domain plus NUL, u16 version, two UUIDs,
    // u64 sequence (big endian), command tag and closed argument bytes.
    // Deliberately excludes nonce; this digest is NOT authentication.
    public func canonicalIntent() -> Data {
        var bytes = Data("ChargeGuard/operation/v2".utf8)
        bytes.append(contentsOf: [0, 0, 2])
        func appendUUID(_ id: UUID) {
            let u = id.uuid
            bytes.append(contentsOf: [u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7,
                                      u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15])
        }
        appendUUID(requestID)
        appendUUID(sessionID)
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8(truncatingIfNeeded: sequence >> shift))
        }
        switch command {
        case .syntheticStatus:
            bytes.append(1)
        case .mockOperation(let scenario):
            bytes.append(2)
            switch scenario {
            case .hysteresis: bytes.append(1)
            case .dischargeRecovery: bytes.append(2)
            case .thermalConflict: bytes.append(3)
            case .recoveryTimeout: bytes.append(4)
            case .sleepWake: bytes.append(5)
            case .thermalEscalation: bytes.append(6)
            }
        case .recoveryLookup(let operation):
            bytes.append(3)
            appendUUID(operation)
        }
        return bytes
    }

    public func operationDigest() -> Data {
        Data(SHA256.hash(data: canonicalIntent()))
    }
}

public enum OfflineIPCResult: String, Equatable, Sendable {
    case denied, unavailable, reviewRequired, syntheticStatus, mockCompleted, syntheticHistory
}

public struct OfflineIPCReply: Equatable, Sendable {
    public let requestID: UUID
    public let sessionID: UUID
    public let sequence: UInt64
    public let result: OfflineIPCResult
    public var executionAuthorized: Bool { false }

    public init(for request: OfflineIPCRequest, result: OfflineIPCResult) throws {
        guard OfflineIPCCodec.permits(result, for: request.command) else {
            throw OfflineIPCError.unknownResult
        }
        requestID = request.requestID
        sessionID = request.sessionID
        sequence = request.sequence
        self.result = result
    }
}

public enum OfflineIPCCodec {
    fileprivate static func validNonce(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    private static func identifier(_ value: String) throws -> UUID {
        guard value.utf8.count == 36, let id = UUID(uuidString: value),
              id.uuidString.lowercased() == value else { throw OfflineIPCError.invalidIdentifier }
        return id
    }

    private static func sequence(_ value: String) throws -> UInt64 {
        let bytes = Array(value.utf8)
        guard (1...20).contains(bytes.count), let first = bytes.first,
              (49...57).contains(first), bytes.allSatisfy({ (48...57).contains($0) }),
              let number = UInt64(value), number > 0 else { throw OfflineIPCError.invalidSequence }
        return number
    }

    private static func root(_ data: Data, limit: Int) throws -> [String: WireValue] {
        guard !data.isEmpty else { throw OfflineIPCError.empty }
        guard data.count <= limit else { throw OfflineIPCError.tooLarge }
        guard String(data: data, encoding: .utf8) != nil else { throw OfflineIPCError.malformed }
        var parser = WireParser(bytes: Array(data))
        let value = try parser.object(depth: 1)
        parser.space()
        guard parser.index == parser.bytes.count else { throw OfflineIPCError.malformed }
        guard case .version2? = value["version"] else { throw OfflineIPCError.unsupportedVersion }
        return value
    }

    private static func string(_ object: [String: WireValue], _ key: String) throws -> String {
        guard case .string(let value)? = object[key] else { throw OfflineIPCError.invalidFields }
        return value
    }

    public static func decodeRequest(_ data: Data) throws -> OfflineIPCRequest {
        let o = try root(data, limit: OfflineIPCVersion2.maximumRequestBytes)
        guard Set(o.keys) == Set(["version", "requestID", "sessionID", "nonce",
                                 "sequence", "command", "arguments"]),
              case .object(let args)? = o["arguments"] else { throw OfflineIPCError.invalidFields }
        let command: OfflineIPCCommand
        switch try string(o, "command") {
        case "syntheticStatus":
            guard args.isEmpty else { throw OfflineIPCError.invalidFields }
            command = .syntheticStatus
        case "mockOperation":
            guard Set(args.keys) == Set(["scenario"]),
                  let scenario = IPCScenario(rawValue: try string(args, "scenario"))
            else { throw OfflineIPCError.invalidFields }
            command = .mockOperation(scenario)
        case "recoveryLookup":
            guard Set(args.keys) == Set(["operationID"]) else { throw OfflineIPCError.invalidFields }
            command = .recoveryLookup(try identifier(string(args, "operationID")))
        default:
            throw OfflineIPCError.unknownCommand
        }
        return try OfflineIPCRequest(requestID: identifier(string(o, "requestID")),
            sessionID: identifier(string(o, "sessionID")), nonce: string(o, "nonce"),
            sequence: sequence(string(o, "sequence")), command: command)
    }

    public static func encodeRequest(_ request: OfflineIPCRequest) throws -> Data {
        let command: String
        let arguments: [String: String]
        switch request.command {
        case .syntheticStatus: command = "syntheticStatus"; arguments = [:]
        case .mockOperation(let scenario):
            command = "mockOperation"; arguments = ["scenario": scenario.rawValue]
        case .recoveryLookup(let id):
            command = "recoveryLookup"; arguments = ["operationID": id.uuidString.lowercased()]
        }
        let object: [String: Any] = ["version": OfflineIPCVersion2.version,
            "requestID": request.requestID.uuidString.lowercased(),
            "sessionID": request.sessionID.uuidString.lowercased(), "nonce": request.nonce,
            "sequence": String(request.sequence), "command": command, "arguments": arguments]
        return try encode(object, limit: OfflineIPCVersion2.maximumRequestBytes)
    }

    fileprivate static func permits(_ result: OfflineIPCResult, for command: OfflineIPCCommand) -> Bool {
        switch (result, command) {
        case (.denied, _), (.unavailable, _), (.reviewRequired, _): return true
        case (.syntheticStatus, .syntheticStatus), (.mockCompleted, .mockOperation(_)),
             (.syntheticHistory, .recoveryLookup(_)): return true
        default: return false
        }
    }

    public static func encodeReply(_ reply: OfflineIPCReply) throws -> Data {
        try encode(["version": OfflineIPCVersion2.version,
                    "requestID": reply.requestID.uuidString.lowercased(),
                    "sessionID": reply.sessionID.uuidString.lowercased(),
                    "sequence": String(reply.sequence), "result": reply.result.rawValue],
                   limit: OfflineIPCVersion2.maximumResponseBytes)
    }

    // No correlation-free success API. Results are synthetic only.
    public static func decodeReply(_ data: Data, for request: OfflineIPCRequest) throws -> OfflineIPCReply {
        let o = try root(data, limit: OfflineIPCVersion2.maximumResponseBytes)
        guard Set(o.keys) == Set(["version", "requestID", "sessionID", "sequence", "result"])
        else { throw OfflineIPCError.invalidFields }
        guard try identifier(string(o, "requestID")) == request.requestID,
              try identifier(string(o, "sessionID")) == request.sessionID,
              try sequence(string(o, "sequence")) == request.sequence
        else { throw OfflineIPCError.correlationMismatch }
        guard let result = OfflineIPCResult(rawValue: try string(o, "result")) else {
            throw OfflineIPCError.unknownResult
        }
        return try OfflineIPCReply(for: request, result: result)
    }

    private static func encode(_ object: [String: Any], limit: Int) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard data.count <= limit else { throw OfflineIPCError.tooLarge }
        return data
    }
}

// Closed JSON subset: objects, strings and exact numeric token 2 only.
// No arrays, booleans, null, coercions, or arbitrary numeric grammar.
// Every string token is decoded by Foundation, after bounded scanning.
// Duplicate keys are checked on decoded values, including escape aliases.
private indirect enum WireValue {
    case object([String: WireValue])
    case string(String)
    case version2
}

private struct WireParser {
    let bytes: [UInt8]
    var index = 0
    var fields = 0
    var current: UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func space() {
        while let c = current, c == 9 || c == 10 || c == 13 || c == 32 { index += 1 }
    }

    mutating func take(_ byte: UInt8) -> Bool {
        space()
        guard current == byte else { return false }
        index += 1
        return true
    }

    mutating func string() throws -> String {
        space()
        let start = index
        guard current == 34 else { throw OfflineIPCError.malformed }
        index += 1
        while let c = current {
            index += 1
            if c == 34 {
                guard let value = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index]))
                else { throw OfflineIPCError.malformed }
                return value
            }
            guard c >= 32 else { throw OfflineIPCError.malformed }
            if c == 92 {
                guard current != nil else { throw OfflineIPCError.malformed }
                index += 1
            }
        }
        throw OfflineIPCError.malformed
    }

    mutating func object(depth: Int) throws -> [String: WireValue] {
        guard depth <= OfflineIPCVersion2.maximumDepth, take(123) else {
            throw OfflineIPCError.malformed
        }
        var result: [String: WireValue] = [:]
        if take(125) { return result }
        while true {
            let key = try string()
            guard result[key] == nil, fields < OfflineIPCVersion2.maximumFields, take(58) else {
                throw OfflineIPCError.malformed
            }
            fields += 1
            space()
            let value: WireValue
            switch current {
            case 123: value = .object(try object(depth: depth + 1))
            case 34: value = .string(try string())
            case 50: index += 1; value = .version2
            default: throw OfflineIPCError.malformed
            }
            result[key] = value
            if take(125) { return result }
            guard take(44) else { throw OfflineIPCError.malformed }
        }
    }
}

import Foundation
import ChargeGuardCore

public enum HelperMode: String, Codable, Sendable {
    case statusOnly, simulation
}

public struct HelperStatus: Encodable, Sendable {
    public let protocolVersion = IPCProtocol.version
    public let mode: HelperMode
    public let transport: String
    public let hardwareControlAvailable = false
    public let peerAuthenticated = false
    public let supportedCommands: [IPCCommand]

    public init(mode: HelperMode, anonymousXPC: Bool = false) {
        self.mode = mode
        transport = anonymousXPC ? "anonymousXPC" : "inProcess"
        supportedCommands = mode == .simulation ? IPCCommand.allCases : [.getStatus]
    }
}

// Result constructors prevent error/payload ambiguity. All output is
// informational or simulated, not an authorization grant.
public struct IPCResponse: Encodable, Sendable {
    public let version = IPCProtocol.version
    public let requestID: UUID?
    public let ok: Bool
    public let executionAuthorized = false
    public let error: IPCErrorCode?
    public let status: HelperStatus?
    public let snapshot: BatterySnapshot?
    public let scenarios: [IPCScenario]?
    public let report: ScenarioReport?

    private init(requestID: UUID?, error: IPCErrorCode? = nil, status: HelperStatus? = nil,
                 snapshot: BatterySnapshot? = nil, scenarios: [IPCScenario]? = nil,
                 report: ScenarioReport? = nil) {
        self.requestID = requestID
        self.error = error
        ok = error == nil
        self.status = status
        self.snapshot = snapshot
        self.scenarios = scenarios
        self.report = report
    }

    public static func failure(_ error: IPCErrorCode, requestID: UUID?) -> Self {
        .init(requestID: requestID, error: error)
    }
    public static func status(_ status: HelperStatus, requestID: UUID) -> Self {
        .init(requestID: requestID, status: status)
    }
    public static func snapshot(_ snapshot: BatterySnapshot, requestID: UUID) -> Self {
        .init(requestID: requestID, snapshot: snapshot)
    }
    public static func scenarios(_ scenarios: [IPCScenario], requestID: UUID) -> Self {
        .init(requestID: requestID, scenarios: scenarios)
    }
    public static func report(_ report: ScenarioReport, requestID: UUID) -> Self {
        .init(requestID: requestID, report: report)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        guard data.count <= IPCProtocol.maximumResponseBytes else { throw IPCErrorCode.responseTooLarge }
        return data
    }
}

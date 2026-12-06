import Foundation
import ChargeGuardIPC

public enum SecurityAuditEvent: String, Encodable, Sendable {
    case accepted, unauthorizedPeer, malformedRequest, simulationDisabled
    case rateLimited, replayedRequest, sessionCapacityExceeded, securityClockFault, replayLedgerUnavailable
}

// Bounded, privacy-minimized in-memory diagnostic. No raw request, UUID,
// UID, PID, signature, file path, or telemetry.
public struct SecurityAuditRecord: Encodable, Equatable, Sendable {
    public let event: SecurityAuditEvent
    public let command: IPCCommand?
}

public enum RequestReplayAdmissionError: Error, Equatable, Sendable {
    case simulationRequired
    case ownerBusy
    case hostMismatch
    case replayedRequest
    case capacityExceeded
    case invalidClock
    case storageFailure
}

public struct RequestReplayReceipt: Equatable, Sendable {
    public let sessionID: UUID
    public let sequence: UInt64

    public init(sessionID: UUID, sequence: UInt64) {
        self.sessionID = sessionID
        self.sequence = sequence
    }
}

public protocol RequestReplayAdmission: Sendable {
    // Implementations must durably commit before returning a receipt.
    func admit(requestID: UUID, command: IPCCommand,
               now: TimeInterval) throws -> RequestReplayReceipt
}

public final class RequestSecurityGate: @unchecked Sendable {
    public static let maximumRequestsPerWindow = 16
    public static let windowSeconds: TimeInterval = 10
    public static let maximumRequestIDs = 256
    public static let maximumAuditRecords = 64

    private let lock = NSLock()
    private let service: HelperService
    private let host: PeerIdentity
    private let clock: @Sendable () -> TimeInterval
    private let replayAdmission: (any RequestReplayAdmission)?
    private var timestamps: [TimeInterval] = []
    private var acceptedIDs = Set<UUID>()
    private var audit: [SecurityAuditRecord] = []
    private var lastNow: TimeInterval?
    private var clockFault = false
    private var replayLedgerFault = false

    public init(service: HelperService, host: PeerIdentity,
                clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                replayAdmission: (any RequestReplayAdmission)? = nil) {
        self.service = service
        self.host = host
        self.clock = clock
        self.replayAdmission = replayAdmission
    }

    public func auditSnapshot() -> [SecurityAuditRecord] {
        lock.lock()
        defer { lock.unlock() }
        return audit
    }

    // A single gate is shared by all connections to one anonymous listener.
    // Parsing is bounded by the codec; all attempts from the matched peer
    // count against the rate limit, including malformed and duplicate requests.
    public func handle(_ data: Data, peer: PeerIdentity) -> IPCResponse {
        let decoded = IPCRequestCodec.decode(data)
        let id: UUID?
        let request: IPCRequest?
        switch decoded {
        case .request(let value): id = value.requestID; request = value
        case .rejection(_, let value): id = value; request = nil
        }
        lock.lock()
        func record(_ event: SecurityAuditEvent) {
            audit.append(.init(event: event, command: request?.command))
            if audit.count > Self.maximumAuditRecords { audit.removeFirst() }
        }
        func reject(_ error: IPCErrorCode, _ event: SecurityAuditEvent) -> IPCResponse {
            record(event)
            lock.unlock()
            return .failure(error, requestID: id)
        }

        let scope = PeerAuthorization.anonymousTest(peer: peer, host: host, mode: service.mode)
        guard scope != .denied else { return reject(.unauthorizedPeer, .unauthorizedPeer) }
        let now = clock()
        guard !clockFault, now.isFinite, now >= 0, lastNow.map({ now >= $0 }) ?? true else {
            clockFault = true
            return reject(.securityClockFault, .securityClockFault)
        }
        lastNow = now
        timestamps.removeAll { now - $0 >= Self.windowSeconds }
        guard timestamps.count < Self.maximumRequestsPerWindow else {
            return reject(.rateLimited, .rateLimited)
        }
        timestamps.append(now)
        guard let request else {
            if case .rejection(let error, _) = decoded { return reject(error, .malformedRequest) }
            return reject(.internalError, .malformedRequest)
        }
        guard PeerAuthorization.permits(request.command, scope: scope) else {
            return reject(.simulationDisabled, .simulationDisabled)
        }
        guard !replayLedgerFault else {
            return reject(.internalError, .replayLedgerUnavailable)
        }
        guard !acceptedIDs.contains(request.requestID) else {
            return reject(.replayedRequest, .replayedRequest)
        }
        // No eviction: do not reopen previously accepted request IDs.
        guard acceptedIDs.count < Self.maximumRequestIDs else {
            return reject(.sessionCapacityExceeded, .sessionCapacityExceeded)
        }
        if let replayAdmission {
            do {
                _ = try replayAdmission.admit(requestID: request.requestID,
                                              command: request.command, now: now)
            } catch let error as RequestReplayAdmissionError {
                switch error {
                case .replayedRequest:
                    return reject(.replayedRequest, .replayedRequest)
                case .capacityExceeded:
                    return reject(.sessionCapacityExceeded, .sessionCapacityExceeded)
                case .invalidClock:
                    clockFault = true
                    return reject(.securityClockFault, .securityClockFault)
                case .simulationRequired, .ownerBusy, .hostMismatch, .storageFailure:
                    replayLedgerFault = true
                    return reject(.internalError, .replayLedgerUnavailable)
                }
            } catch {
                replayLedgerFault = true
                return reject(.internalError, .replayLedgerUnavailable)
            }
        }
        acceptedIDs.insert(request.requestID)
        record(.accepted)
        lock.unlock()
        // The service is immutable, stateless and mock-only. Admission is
        // atomic, but no lock is held during potentially expensive work.
        return service.handle(request)
    }

    public func reply(to data: Data, peer: PeerIdentity) -> Data {
        let response = handle(data, peer: peer)
        do { return try response.encoded() }
        catch let error as IPCErrorCode {
            return (try? IPCResponse.failure(error, requestID: response.requestID).encoded()) ?? Data()
        } catch {
            return (try? IPCResponse.failure(.internalError, requestID: response.requestID).encoded()) ?? Data()
        }
    }
}

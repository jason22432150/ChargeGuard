#if os(macOS)
import Foundation
import ChargeGuardIPC

enum OfflineWriterError: Error, Equatable, Sendable {
    case wrongCommand, busy, reviewRequired, replay, capacity
    case staleOperation, invalidPhase
}

enum OfflineWriterPhase: String, Equatable, Sendable {
    case idle, prepared, dispatched, acknowledged, verified, abortedBeforeDispatch, reviewRequired
}

// Object identity is the callback token; no caller-supplied UUID alone can
// complete a transaction. No native executor, OS or service interface.
final class OfflineWriterToken: Sendable {
    fileprivate init() {}
}

struct OfflineWriterDiagnostics: Equatable, Sendable {
    let phase: OfflineWriterPhase
    let writerHeld: Bool
    let admittedCount: Int
    let mockDispatchCount: Int
    let acknowledgementObserved: Bool
    let readbackObserved: Bool
    let clockFaultLatched: Bool
    var executionAuthorized: Bool { false }
    var productionAvailable: Bool { false }
}

// Concrete counter-only spy, not an injectable executor. Its handoff has no
// callback, blocking work, I/O, native access or ability to throw.
private struct OfflineMockExecutorSpy {
    private(set) var count = 0
    mutating func handoff() { count += 1 }
}

// Owns its private SessionManager. All coordinator APIs serialize in the
// same lock (coordinator -> manager only); no external callback under lock.
// In-memory state only: R04 must replace admission with durable preparation.
final class OfflineSingleWriterCoordinator: @unchecked Sendable {
    static let maximumAdmissions = 256

    private struct Operation {
        let token: OfflineWriterToken
        let connection: OfflineFixtureConnection
        let reservation: OfflineSessionReservation
        var phase: OfflineWriterPhase = .prepared
        var acknowledgement: Bool?
        var readback: Bool?
    }

    private let lock = NSLock()
    private let sessions: OfflineSessionManager
    private var active: Operation?
    private var lastPhase: OfflineWriterPhase = .idle
    private var usedIDs = Set<UUID>()
    private var spy = OfflineMockExecutorSpy()

    init(simulationAllowed: Bool = false) throws {
        sessions = try OfflineSessionManager(simulationAllowed: simulationAllowed)
    }

    // Only a provably pre-handoff operation can release its writer on revoke.
    // Once handed off, preserve evidence and hold writer until future review.
    private func invalidateActive() {
        guard var operation = active else { return }
        if operation.phase == .prepared {
            active = nil
            lastPhase = .abortedBeforeDispatch
        } else {
            operation.phase = .reviewRequired
            active = operation
            lastPhase = .reviewRequired
        }
    }

    private func observe(_ now: TimeInterval) throws {
        do {
            try sessions.observeTime(now)
        } catch {
            invalidateActive()
            throw error
        }
        if let operation = active, operation.phase != .reviewRequired {
            do {
                try sessions.validateCommitted(operation.reservation, on: operation.connection, now: now)
            } catch {
                invalidateActive()
                if error as? OfflineSessionError == .clockFault { throw error }
            }
        }
    }

    func register(scope: OfflineSessionScope, now: TimeInterval) throws -> OfflineFixtureConnection {
        lock.lock()
        defer { lock.unlock() }
        try observe(now)
        return try sessions.register(scope: scope, now: now)
    }

    func open(_ handle: OfflineFixtureConnection, now: TimeInterval) throws -> OfflineSessionGrant {
        lock.lock()
        defer { lock.unlock() }
        try observe(now)
        return try sessions.open(handle, now: now)
    }

    // Admission reserves a global writer AND consumes the request ID and
    // sequence in memory before any mock handoff. Busy/denied requests do not
    // consume sequence; they still count toward SessionManager rate limits.
    func prepare(_ data: Data, on handle: OfflineFixtureConnection,
                 now: TimeInterval) throws -> OfflineWriterToken {
        lock.lock()
        defer { lock.unlock() }
        try observe(now)
        let reservation: OfflineSessionReservation
        do {
            reservation = try sessions.reserve(data, on: handle, now: now)
        } catch {
            // A wrong nonce/session may revoke the current writer's session.
            try observe(now)
            throw error
        }
        do {
            guard case .mockOperation = reservation.request.command else {
                throw OfflineWriterError.wrongCommand
            }
            guard active == nil else {
                throw active?.phase == .reviewRequired ? OfflineWriterError.reviewRequired : OfflineWriterError.busy
            }
            guard !usedIDs.contains(reservation.request.requestID) else { throw OfflineWriterError.replay }
            guard usedIDs.count < Self.maximumAdmissions else { throw OfflineWriterError.capacity }
        } catch {
            try sessions.finish(reservation, on: handle, admitted: false, now: now)
            throw error
        }
        try sessions.commitPending(reservation, on: handle, now: now)
        usedIDs.insert(reservation.request.requestID)
        let token = OfflineWriterToken()
        active = Operation(token: token, connection: handle, reservation: reservation)
        lastPhase = .prepared
        return token
    }

    // This lock is the fixture revocation/handoff linearization point.
    // Only a concrete counter increment is performed, not arbitrary code.
    func dispatch(_ token: OfflineWriterToken, now: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        try observe(now)
        guard var operation = active, operation.token === token else { throw OfflineWriterError.staleOperation }
        guard operation.phase == .prepared else { throw OfflineWriterError.invalidPhase }
        operation.phase = .dispatched
        active = operation
        lastPhase = .dispatched
        spy.handoff()
    }

    // Late evidence after revocation is retained for the same transaction
    // only; it never clears review or permits another dispatch.
    func acknowledge(_ token: OfflineWriterToken, succeeded: Bool, now: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        try observe(now)
        guard var operation = active, operation.token === token else { throw OfflineWriterError.staleOperation }
        guard operation.phase == .dispatched || operation.phase == .reviewRequired,
              operation.acknowledgement == nil else { throw OfflineWriterError.invalidPhase }
        operation.acknowledgement = succeeded
        if operation.phase != .reviewRequired {
            operation.phase = succeeded ? .acknowledged : .reviewRequired
        }
        active = operation
        lastPhase = operation.phase
    }

    // Independent synthetic readback, not hardware observation. ACK alone
    // cannot complete; out-of-order evidence is conservatively quarantined.
    func confirm(_ token: OfflineWriterToken, matches: Bool,
                 now: TimeInterval) throws -> OfflineIPCReply? {
        lock.lock()
        defer { lock.unlock() }
        try observe(now)
        guard var operation = active, operation.token === token else { throw OfflineWriterError.staleOperation }
        guard operation.phase == .dispatched || operation.phase == .acknowledged ||
              operation.phase == .reviewRequired, operation.readback == nil
        else { throw OfflineWriterError.invalidPhase }
        operation.readback = matches
        guard operation.phase == .acknowledged, operation.acknowledgement == true, matches else {
            operation.phase = .reviewRequired
            active = operation
            lastPhase = .reviewRequired
            return nil
        }
        do {
            let reply = try OfflineIPCReply(for: operation.reservation.request, result: .mockCompleted)
            try sessions.finish(operation.reservation, on: operation.connection, admitted: true, now: now)
            active = nil
            lastPhase = .verified
            return reply
        } catch {
            operation.phase = .reviewRequired
            active = operation
            lastPhase = .reviewRequired
            throw error
        }
    }

    func revokeAll() {
        lock.lock()
        defer { lock.unlock() }
        sessions.revokeAll()
        invalidateActive()
    }

    func close(_ handle: OfflineFixtureConnection) {
        lock.lock()
        defer { lock.unlock() }
        sessions.close(handle)
        if let operation = active, operation.connection === handle { invalidateActive() }
    }

    func diagnostics() -> OfflineWriterDiagnostics {
        lock.lock()
        defer { lock.unlock() }
        return OfflineWriterDiagnostics(phase: active?.phase ?? lastPhase,
            writerHeld: active != nil, admittedCount: usedIDs.count, mockDispatchCount: spy.count,
            acknowledgementObserved: active?.acknowledgement != nil,
            readbackObserved: active?.readback != nil,
            clockFaultLatched: sessions.diagnostics().clockFaultLatched)
    }
}
#endif

#if os(macOS)
import Foundation
import ChargeGuardIPC

enum OfflineWriterError: Error, Equatable, Sendable {
    case wrongCommand, busy, reviewRequired, replay, capacity
    case staleOperation, invalidPhase, storageFailure, ownerBusy
}

enum OfflineWriterPhase: String, Codable, Equatable, Sendable {
    case idle, prepared, dispatched, acknowledged, verified, abortedBeforeDispatch, reviewRequired
}

// Trusted fixture harness capability, not a persisted identity or OS proof.
// A matching store UUID by itself grants nothing. All entries in one fixture
// store are owned by its explicitly configured synthetic principal.
final class OfflineFixtureRecoveryOwner: Sendable {
    let storeID: UUID
    init(storeID: UUID) { self.storeID = storeID }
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
    let storageFaultLatched: Bool
    let durableFixture: Bool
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
// Optional explicit durable fixture store; legacy in-memory tests remain isolated.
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
    private let store: OfflineTransactionStore?
    private let recoveryOwner: OfflineFixtureRecoveryOwner?
    private var storageFault = false
    private var recoveredReview = false

    init(simulationAllowed: Bool = false) throws {
        sessions = try OfflineSessionManager(simulationAllowed: simulationAllowed)
        store = nil
        recoveryOwner = nil
    }

    // Explicit fixture provisioning or reopen; never a missing-file fallback.
    init(simulationAllowed: Bool, directory: URL, expectedStoreID: UUID,
         mode: OfflineStoreMode, faultAt: OfflineWriterPhase? = nil,
         recoveryOwner: OfflineFixtureRecoveryOwner? = nil) throws {
        sessions = try OfflineSessionManager(simulationAllowed: simulationAllowed)
        guard recoveryOwner.map({ $0.storeID == expectedStoreID }) ?? true else {
            throw OfflineSessionError.denied
        }
        self.recoveryOwner = recoveryOwner
        let opened = try OfflineTransactionStore(directory: directory,
            expectedStoreID: expectedStoreID, mode: mode, faultAt: faultAt)
        store = opened
        usedIDs = Set(opened.entries.map { $0.requestID })
        if let last = opened.entries.last {
            if last.phase == .prepared {
                // The durable dispatch marker is persisted before mock handoff.
                // A validated prepared checkpoint therefore proves no handoff occurred.
                // Convert it to terminal history; never reconstruct a callback or replay.
                do {
                    try opened.transition(requestID: last.requestID,
                        phase: .abortedBeforeDispatch, acknowledgement: nil, readback: nil)
                    lastPhase = .abortedBeforeDispatch
                } catch {
                    // Recovery-write uncertainty is itself a fail-closed condition.
                    storageFault = true
                    recoveredReview = true
                    lastPhase = .reviewRequired
                }
            } else {
                recoveredReview = !last.terminal
                lastPhase = recoveredReview ? .reviewRequired : last.phase
            }
        }
        // No recovered callback token or executor handoff is constructed.
    }

    private func latchStorageFault() {
        storageFault = true
        sessions.revokeAll()
        if var operation = active {
            operation.phase = .reviewRequired
            active = operation
        }
        lastPhase = .reviewRequired
    }

    private func persist(_ operation: Operation) throws {
        do {
            try store?.transition(requestID: operation.reservation.request.requestID,
                phase: operation.phase, acknowledgement: operation.acknowledgement,
                readback: operation.readback)
        } catch {
            latchStorageFault()
            throw OfflineWriterError.storageFailure
        }
    }

    // Only a provably pre-handoff operation can release its writer on revoke.
    // Once handed off, preserve evidence and hold writer until future review.
    private func invalidateActive() {
        guard !storageFault, var operation = active else { return }
        if operation.phase == .prepared {
            operation.phase = .abortedBeforeDispatch
            do {
                try persist(operation)
                active = nil
                lastPhase = .abortedBeforeDispatch
            } catch { /* persist already latched the owner */ }
        } else if operation.phase != .reviewRequired {
            operation.phase = .reviewRequired
            do {
                try persist(operation)
                active = operation
                lastPhase = .reviewRequired
            } catch { /* persist already latched the owner */ }
        }
    }

    private func observe(_ now: TimeInterval) throws {
        guard !storageFault else { throw OfflineWriterError.storageFailure }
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
        guard !storageFault else { throw OfflineWriterError.storageFailure }
    }

    func register(scope: OfflineSessionScope, now: TimeInterval) throws -> OfflineFixtureConnection {
        lock.lock()
        defer { lock.unlock() }
        guard scope != .recoveryOnly else { throw OfflineSessionError.denied }
        try observe(now)
        return try sessions.register(scope: scope, now: now)
    }

    func open(_ handle: OfflineFixtureConnection, now: TimeInterval) throws -> OfflineSessionGrant {
        lock.lock()
        defer { lock.unlock() }
        try observe(now)
        return try sessions.open(handle, now: now)
    }

    // Recovery registration is separate from ordinary simulation registration.
    // A fresh authorized recovery session can obtain a coarse unavailable
    // response even after an owner storage fault. Shared manager limits apply.
    func registerRecovery(owner: OfflineFixtureRecoveryOwner, now: TimeInterval) throws
        -> OfflineFixtureConnection {
        lock.lock()
        defer { lock.unlock() }
        guard let recoveryOwner, recoveryOwner === owner else { throw OfflineSessionError.denied }
        return try sessions.register(scope: .recoveryOnly, now: now)
    }

    func openRecovery(_ handle: OfflineFixtureConnection, now: TimeInterval) throws
        -> OfflineSessionGrant {
        lock.lock()
        defer { lock.unlock() }
        return try sessions.open(handle, now: now, requiredScope: .recoveryOnly)
    }

    // No observe()/invalidateActive()/persist() in the query path: it must
    // never write a checkpoint or perform handoff, even during expiry.
    // Session time checks still revoke expired credentials. A later mutation
    // entry point handles any active operation invalidation before dispatch.
    func recoveryQuery(_ data: Data, on handle: OfflineFixtureConnection,
                       now: TimeInterval) throws -> OfflineIPCReply {
        lock.lock()
        defer { lock.unlock() }
        let reservation = try sessions.reserve(data, on: handle, now: now, requiredScope: .recoveryOnly)
        guard case .recoveryLookup(let operationID) = reservation.request.command else {
            try sessions.finish(reservation, on: handle, admitted: false, now: now)
            throw OfflineWriterError.wrongCommand
        }
        // Read-only admissions consume session sequence and ID, never a
        // durable mutation slot. A lost reply does not permit replay.
        try sessions.finish(reservation, on: handle, admitted: true, now: now)
        var result: OfflineIPCResult = .unavailable
        if !storageFault, let store {
            do {
                result = try store.historyResult(for: operationID)
            } catch {
                // In-memory fail-closed latch only; no write, repair, replay,
                // or successful history disclosure from uncertain storage.
                latchStorageFault()
            }
        }
        return try OfflineIPCReply(for: reservation.request, result: result)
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
            guard !recoveredReview else { throw OfflineWriterError.reviewRequired }
            guard active == nil else {
                throw active?.phase == .reviewRequired ? OfflineWriterError.reviewRequired : OfflineWriterError.busy
            }
            guard !usedIDs.contains(reservation.request.requestID) else { throw OfflineWriterError.replay }
            guard usedIDs.count < Self.maximumAdmissions else { throw OfflineWriterError.capacity }
        } catch {
            try sessions.finish(reservation, on: handle, admitted: false, now: now)
            throw error
        }
        do {
            try store?.append(reservation.request)
            try sessions.commitPending(reservation, on: handle, now: now)
        } catch {
            // A durable prepare may have survived even without a receipt.
            // Do not retry, roll back or dispatch from this owner.
            latchStorageFault()
            throw OfflineWriterError.storageFailure
        }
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
        try persist(operation)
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
        try persist(operation)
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
            try persist(operation)
            active = operation
            lastPhase = .reviewRequired
            return nil
        }
        do {
            let reply = try OfflineIPCReply(for: operation.reservation.request, result: .mockCompleted)
            operation.phase = .verified
            try persist(operation)
            try sessions.finish(operation.reservation, on: operation.connection, admitted: true, now: now)
            active = nil
            lastPhase = .verified
            return reply
        } catch {
            latchStorageFault()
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
        return OfflineWriterDiagnostics(phase: (storageFault || recoveredReview) ? .reviewRequired : (active?.phase ?? lastPhase),
            writerHeld: active != nil || recoveredReview || storageFault,
            admittedCount: usedIDs.count, mockDispatchCount: spy.count,
            acknowledgementObserved: active?.acknowledgement != nil,
            readbackObserved: active?.readback != nil,
            clockFaultLatched: sessions.diagnostics().clockFaultLatched,
            storageFaultLatched: storageFault, durableFixture: store != nil)
    }
}
#endif

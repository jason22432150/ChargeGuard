#if os(macOS)
import Foundation

// Host-side simulated identity only; never decode a token or peer from IPC.
// A single instance owns the journal and serializes all ownership transitions.
public struct OwnerSession: Equatable, Sendable {
    public let id: UUID
    public let generation: Int
    public let peer: PeerIdentity
}

public enum OwnershipStatus: String, Encodable, Sendable {
    case idle, owned, reviewRequired
}
public enum OwnershipReason: String, Encodable, Sendable {
    case startup, acquired, released, userChanged, disconnected, observationExpired
    case serviceUnavailable, clockFault, journalFault
}
public enum OwnershipError: Error, Equatable, Sendable {
    case simulationRequired, reviewRequired, notActiveUser, alreadyOwned
    case invalidSession, staleConsoleObservation, invalidClock, generationExhausted
}

public struct OwnershipSnapshot: Encodable, Sendable {
    public let status: OwnershipStatus
    public let reason: OwnershipReason
    public let generation: Int
    public let hasCheckpoint: Bool
    public let executionAuthorized = false
    public let replayAllowed = false
}

public final class ControlSessionCoordinator {
    public static let consoleValidity: TimeInterval = 15
    private let lock = NSLock()
    private let journal: OperationJournal
    private let simulationAllowed: Bool
    private var owner: OwnerSession?
    private var generation = 0
    private var consoleUID: UInt32?
    private var consoleAt: TimeInterval?
    private var consoleWatermark: TimeInterval?
    private var lastNow: TimeInterval?
    private var reviewRequired: Bool
    private var reason: OwnershipReason = .startup

    public init(directoryURL: URL, simulationAllowed: Bool = false) throws {
        self.simulationAllowed = simulationAllowed
        journal = try OperationJournal(directoryURL: directoryURL, simulationAllowed: simulationAllowed)
        reviewRequired = journal.startup().status == .reviewRequired
    }

    public func snapshot() -> OwnershipSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshotLocked()
    }

    private func snapshotLocked() -> OwnershipSnapshot {
        .init(status: reviewRequired ? .reviewRequired : owner == nil ? .idle : .owned,
              reason: reason, generation: generation, hasCheckpoint: journal.startup().record != nil)
    }

    private func revoke(_ why: OwnershipReason, forceReview: Bool = false) {
        owner = nil
        reason = why
        // Even verified control may still be active. Never treat the last
        // readback or the absence of an in-flight operation as safe handover.
        reviewRequired = reviewRequired || forceReview || journal.startup().record != nil
    }

    private func checkClock(_ now: TimeInterval) throws {
        guard now.isFinite, now >= 0, lastNow.map({ now >= $0 }) ?? true else {
            revoke(.clockFault, forceReview: true)
            throw OwnershipError.invalidClock
        }
        lastNow = now
        if let acquired = consoleAt, now - acquired >= Self.consoleValidity {
            consoleAt = nil
            consoleUID = nil
            if owner != nil { revoke(.observationExpired) }
        }
    }

    // Host must supply the actual acquisition timestamp in order, not the
    // delivery time. This is a test event input, not a native console monitor.
    @discardableResult
    public func observeConsole(uid: UInt32?, acquiredAt: TimeInterval,
                               now: TimeInterval) throws -> OwnershipSnapshot {
        lock.lock()
        defer { lock.unlock() }
        try checkClock(now)
        guard acquiredAt.isFinite, acquiredAt >= 0, acquiredAt <= now,
              now - acquiredAt < Self.consoleValidity,
              consoleWatermark.map({ acquiredAt > $0 }) ?? true else {
            // Ambiguous observations invalidate access, not merely the event.
            consoleUID = nil
            consoleAt = nil
            revoke(.observationExpired, forceReview: owner != nil)
            throw OwnershipError.staleConsoleObservation
        }
        let active = uid.flatMap { $0 == 0 ? nil : $0 }
        if let owner, owner.peer.effectiveUID != active { revoke(.userChanged) }
        consoleUID = active
        consoleAt = acquiredAt
        consoleWatermark = acquiredAt
        return snapshotLocked()
    }

    public func acquire(peer: PeerIdentity, now: TimeInterval) throws -> OwnerSession {
        lock.lock()
        defer { lock.unlock() }
        try checkClock(now)
        guard simulationAllowed else { throw OwnershipError.simulationRequired }
        guard !reviewRequired else { throw OwnershipError.reviewRequired }
        guard consoleAt != nil, peer.pid > 0,
              ActiveUserPolicy.compare(peer: peer, consoleUID: consoleUID) == .matches else {
            throw OwnershipError.notActiveUser
        }
        guard owner == nil else { throw OwnershipError.alreadyOwned }
        guard generation < Int.max else {
            revoke(.clockFault, forceReview: true)
            throw OwnershipError.generationExhausted
        }
        generation += 1
        let token = OwnerSession(id: UUID(), generation: generation, peer: peer)
        owner = token
        reason = .acquired
        return token
    }

    // Runtime preflight: re-read the checkpoint instead of relying only on
    // the journal's cached state. Does not authorize or repair anything.
    internal func validateCheckpoint() throws {
        lock.lock()
        defer { lock.unlock() }
        do { try journal.validateCheckpoint() }
        catch { revoke(.journalFault, forceReview: true); throw error }
    }

    private func validate(_ session: OwnerSession, now: TimeInterval) throws {
        try checkClock(now)
        guard simulationAllowed else { throw OwnershipError.simulationRequired }
        guard !reviewRequired else { throw OwnershipError.reviewRequired }
        guard owner == session else { throw OwnershipError.invalidSession }
        guard consoleAt != nil,
              ActiveUserPolicy.compare(peer: session.peer, consoleUID: consoleUID) == .matches else {
            revoke(.userChanged)
            throw OwnershipError.notActiveUser
        }
    }

    @discardableResult
    public func release(_ session: OwnerSession, now: TimeInterval) throws -> OwnershipSnapshot {
        lock.lock()
        defer { lock.unlock() }
        try validate(session, now: now)
        revoke(.released)
        return snapshotLocked()
    }

    // Ignore delayed disconnect from another generation; never revoke a new
    // owner just because an old connection delivered its invalidation.
    @discardableResult
    public func disconnected(_ session: OwnerSession, now: TimeInterval) throws -> OwnershipSnapshot {
        lock.lock()
        defer { lock.unlock() }
        try checkClock(now)
        if owner == session { revoke(.disconnected) }
        return snapshotLocked()
    }

    @discardableResult
    public func serviceUnavailable(now: TimeInterval) throws -> OwnershipSnapshot {
        lock.lock()
        defer { lock.unlock() }
        try checkClock(now)
        revoke(.serviceUnavailable, forceReview: owner != nil)
        consoleUID = nil
        consoleAt = nil
        return snapshotLocked()
    }

    @discardableResult
    public func tick(now: TimeInterval) throws -> OwnershipSnapshot {
        lock.lock()
        defer { lock.unlock() }
        try checkClock(now)
        return snapshotLocked()
    }

    // All mock operations go through the owner gate and persist a checkpoint
    // before returning it. There is no real executor or automatic recovery.
    public func begin(_ operation: JournalOperation, session: OwnerSession,
                      inhibitCharging: Bool = false, now: TimeInterval) throws -> JournalRecord {
        lock.lock()
        defer { lock.unlock() }
        try validate(session, now: now)
        do {
            return try journal.begin(operation, inhibitCharging: inhibitCharging, now: now)
        } catch {
            revoke(.journalFault, forceReview: true)
            throw error
        }
    }

    public func acknowledge(_ feedback: JournalAcknowledgement, session: OwnerSession,
                            now: TimeInterval) throws -> JournalRecord {
        lock.lock()
        defer { lock.unlock() }
        try validate(session, now: now)
        do {
            let record = try journal.acknowledge(feedback, now: now)
            if record.phase == .failed { revoke(.journalFault, forceReview: true) }
            return record
        } catch {
            revoke(.journalFault, forceReview: true)
            throw error
        }
    }

    public func verify(_ sample: JournalReadback, session: OwnerSession,
                       now: TimeInterval) throws -> JournalRecord {
        lock.lock()
        defer { lock.unlock() }
        try validate(session, now: now)
        do {
            let record = try journal.verify(sample, now: now)
            if record.phase == .failed { revoke(.journalFault, forceReview: true) }
            return record
        } catch {
            revoke(.journalFault, forceReview: true)
            throw error
        }
    }
}
#endif

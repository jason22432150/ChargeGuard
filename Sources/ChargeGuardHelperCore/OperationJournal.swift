import Foundation
import CryptoKit

public enum JournalOperation: String, Codable, Sendable {
    case allowCharging, inhibitCharging, forceDischarge, restoreAdapter, restoreSystem
}
public enum JournalPhase: String, Codable, Sendable {
    case prepared, acknowledged, verified, failed
}
public enum JournalFailure: String, Codable, Sendable {
    case executorFailed, acknowledgementTimeout, observationTimeout, readbackMismatch
}
public enum JournalError: Error, Equatable, Sendable {
    case simulationRequired, reviewRequired, operationPending, invalidTransition
    case mismatchedOperation, invalidClock, invalidConstraint, integrityFailure, unsupportedVersion
}
public struct JournalRecord: Codable, Equatable, Sendable {
    public let id: UUID
    public let sessionID: UUID
    public let operation: JournalOperation
    public let inhibitCharging: Bool
    public fileprivate(set) var phase: JournalPhase
    public let preparedAt: TimeInterval
    public fileprivate(set) var acknowledgedAt: TimeInterval?
    public fileprivate(set) var finishedAt: TimeInterval?
    public fileprivate(set) var failure: JournalFailure?
}
public enum JournalStartupStatus: String, Encodable, Sendable {
    case noRecord, reviewRequired
}
public struct JournalStartup: Encodable, Sendable {
    public let status: JournalStartupStatus
    public let record: JournalRecord?
    public let executionAuthorized = false
    public let replayAllowed = false
}

// Explicit scripted executor feedback, not trusted hardware evidence.
public struct JournalAcknowledgement: Sendable {
    public let id: UUID
    public let operation: JournalOperation
    public let succeeded: Bool
    public init(id: UUID, operation: JournalOperation, succeeded: Bool) {
        self.id = id; self.operation = operation; self.succeeded = succeeded
    }
}
// Independent simulated control readback, not a live BatterySnapshot or SOC.
public struct JournalReadback: Sendable {
    public let id: UUID
    public let operation: JournalOperation
    public let acquiredAt: TimeInterval
    public let adapterConnected: Bool
    public let chargingPermitted: Bool
    public let forcedDischarge: Bool
    public let systemManaged: Bool
    public init(id: UUID, operation: JournalOperation, acquiredAt: TimeInterval,
                adapterConnected: Bool, chargingPermitted: Bool, forcedDischarge: Bool,
                systemManaged: Bool = false) {
        self.id = id; self.operation = operation; self.acquiredAt = acquiredAt
        self.adapterConnected = adapterConnected; self.chargingPermitted = chargingPermitted
        self.forcedDischarge = forcedDischarge
        self.systemManaged = systemManaged
    }
}

enum JournalCodec {
    static let maximumBytes = 16384
    struct Envelope: Codable {
        let schemaVersion: Int
        let record: JournalRecord
        let checksum: String
    }
    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }
    private static func checksum(_ record: JournalRecord) throws -> String {
        SHA256.hash(data: try encoder().encode(record)).map { String(format: "%02x", Int($0)) }.joined()
    }
    static func encode(_ record: JournalRecord) throws -> Data {
        try encoder().encode(Envelope(schemaVersion: 1, record: record, checksum: checksum(record)))
    }
    static func decode(_ data: Data) throws -> JournalRecord {
        guard data.count <= maximumBytes else { throw JournalError.integrityFailure }
        struct Header: Decodable { let schemaVersion: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else {
            throw JournalError.integrityFailure
        }
        guard header.schemaVersion == 1 else { throw JournalError.unsupportedVersion }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.checksum == (try? checksum(envelope.record)),
              data == (try? encode(envelope.record)) else { throw JournalError.integrityFailure }
        // Canonical byte comparison rejects unknown/duplicate fields and
        // alternate encodings. Checksum detects accidental corruption only.
        let r = envelope.record
        guard r.preparedAt.isFinite, r.preparedAt >= 0 else { throw JournalError.integrityFailure }
        if let ack = r.acknowledgedAt {
            guard ack.isFinite, ack >= r.preparedAt,
                  ack - r.preparedAt < 5 else { throw JournalError.integrityFailure }
        }
        if let finish = r.finishedAt {
            guard finish.isFinite, finish >= (r.acknowledgedAt ?? r.preparedAt) else {
                throw JournalError.integrityFailure
            }
        }
        switch r.phase {
        case .prepared:
            guard r.acknowledgedAt == nil, r.finishedAt == nil, r.failure == nil else { throw JournalError.integrityFailure }
        case .acknowledged:
            guard r.acknowledgedAt != nil, r.finishedAt == nil, r.failure == nil else { throw JournalError.integrityFailure }
        case .verified:
            guard let ack = r.acknowledgedAt, let finish = r.finishedAt, finish > ack,
                  finish - ack < 10, r.failure == nil else { throw JournalError.integrityFailure }
        case .failed:
            guard r.finishedAt != nil, r.failure != nil else { throw JournalError.integrityFailure }
        }
        guard !r.inhibitCharging || (r.operation != .allowCharging && r.operation != .forceDischarge && r.operation != .restoreSystem)
        else { throw JournalError.integrityFailure }
        return r
    }
}

#if os(macOS)
// Single writer, fixture directory only. Latest checkpoint, NOT an append-only
// audit log. A reopened checkpoint is always review-only, even if verified.
// No hardware executor or replay path exists.
public final class OperationJournal {
    public static let acknowledgementTimeout: TimeInterval = 5
    public static let observationTimeout: TimeInterval = 10
    private static let filename = "operation-journal.json"
    private let storage: PrivateFileStorage
    private let lock = NSLock()
    private let sessionID = UUID()
    private let simulationAllowed: Bool
    private var record: JournalRecord?
    private var reviewRequired: Bool
    private var lastNow: TimeInterval?

    public init(directoryURL: URL, simulationAllowed: Bool = false) throws {
        storage = try PrivateFileStorage(directoryURL: directoryURL)
        self.simulationAllowed = simulationAllowed
        let data = try storage.readFile(Self.filename, maximumBytes: JournalCodec.maximumBytes)
        record = try data.map(JournalCodec.decode)
        reviewRequired = record != nil
    }

    public func startup() -> JournalStartup {
        lock.lock()
        defer { lock.unlock() }
        return .init(status: reviewRequired ? .reviewRequired : (record == nil ? .noRecord : .reviewRequired),
                     record: record)
    }

    internal func validateCheckpoint() throws {
        lock.lock()
        defer { lock.unlock() }
        try validateCheckpointLocked()
    }

    private func validateCheckpointLocked() throws {
        do {
            let current = try storage.readFile(Self.filename, maximumBytes: JournalCodec.maximumBytes)
            guard try current.map(JournalCodec.decode) == record else { throw JournalError.integrityFailure }
        } catch {
            reviewRequired = true
            throw error
        }
    }

    private func check(_ now: TimeInterval) throws {
        guard simulationAllowed else { throw JournalError.simulationRequired }
        guard !reviewRequired else { throw JournalError.reviewRequired }
        guard now.isFinite, now >= 0, lastNow.map({ now >= $0 }) ?? true else {
            reviewRequired = true
            throw JournalError.invalidClock
        }
        lastNow = now
        // Detect external changes under the single-writer contract; this is
        // not a substitute for a cross-process lock or trusted filesystem.
        try validateCheckpointLocked()
    }

    private func commit(_ next: JournalRecord) throws -> JournalRecord {
        do {
            try storage.atomicWrite(JournalCodec.encode(next), name: Self.filename)
        } catch {
            // A failed/uncertain write cannot justify another operation.
            reviewRequired = true
            throw error
        }
        record = next
        if next.phase == .failed { reviewRequired = true }
        return next
    }

    public func begin(_ operation: JournalOperation, inhibitCharging: Bool = false,
                      now: TimeInterval) throws -> JournalRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        guard record == nil || record?.phase == .verified else { throw JournalError.operationPending }
        guard !inhibitCharging || (operation != .allowCharging && operation != .forceDischarge && operation != .restoreSystem)
        else { throw JournalError.invalidConstraint }
        // Return prepared record only after file and directory sync succeed.
        return try commit(.init(id: UUID(), sessionID: sessionID, operation: operation,
            inhibitCharging: inhibitCharging, phase: .prepared, preparedAt: now))
    }

    public func acknowledge(_ feedback: JournalAcknowledgement, now: TimeInterval) throws -> JournalRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        guard var next = record, next.phase == .prepared else { throw JournalError.invalidTransition }
        guard next.id == feedback.id, next.operation == feedback.operation else { throw JournalError.mismatchedOperation }
        if now - next.preparedAt >= Self.acknowledgementTimeout || !feedback.succeeded {
            next.phase = .failed
            next.finishedAt = now
            next.failure = now - next.preparedAt >= Self.acknowledgementTimeout ? .acknowledgementTimeout : .executorFailed
        } else {
            next.phase = .acknowledged
            next.acknowledgedAt = now
        }
        return try commit(next)
    }

    public func verify(_ sample: JournalReadback, now: TimeInterval) throws -> JournalRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        guard var next = record, next.phase == .acknowledged, let ack = next.acknowledgedAt
        else { throw JournalError.invalidTransition }
        guard next.id == sample.id, next.operation == sample.operation else { throw JournalError.mismatchedOperation }
        guard sample.acquiredAt.isFinite, sample.acquiredAt > ack, sample.acquiredAt <= now
        else { throw JournalError.invalidClock }
        let matches: Bool
        switch next.operation {
        case .allowCharging:
            matches = sample.adapterConnected && sample.chargingPermitted && !sample.forcedDischarge
        case .inhibitCharging:
            matches = sample.adapterConnected && !sample.chargingPermitted && !sample.forcedDischarge
        case .forceDischarge:
            matches = sample.adapterConnected && !sample.chargingPermitted && sample.forcedDischarge
        case .restoreAdapter:
            matches = sample.adapterConnected && !sample.forcedDischarge &&
                (!next.inhibitCharging || !sample.chargingPermitted)
        case .restoreSystem:
            matches = sample.adapterConnected && !sample.forcedDischarge && sample.systemManaged && !next.inhibitCharging
        }
        next.finishedAt = now
        if now - ack >= Self.observationTimeout {
            next.phase = .failed; next.failure = .observationTimeout
        } else if !matches {
            next.phase = .failed; next.failure = .readbackMismatch
        } else {
            next.phase = .verified
        }
        return try commit(next)
    }
}
#endif

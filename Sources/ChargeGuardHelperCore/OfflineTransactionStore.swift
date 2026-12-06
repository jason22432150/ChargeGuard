#if os(macOS)
import Foundation
import CryptoKit
import ChargeGuardIPC

enum OfflineStoreMode { case provisionNew, reopenExisting }

// One bounded atomic fixture record: replay ID, intent and original synthetic
// snapshot are committed together. Not a production journal or hardware state.
struct OfflineDurableEntry: Codable, Equatable {
    let ordinal: Int
    let requestID: UUID
    let sessionID: UUID
    let sequence: UInt64
    let scenario: IPCScenario
    let digest: Data
    let originalSnapshot: String
    var phase: OfflineWriterPhase
    var acknowledgement: Bool?
    var readback: Bool?

    var terminal: Bool { phase == .verified || phase == .abortedBeforeDispatch }

    init(request: OfflineIPCRequest, ordinal: Int) throws {
        guard case .mockOperation(let scenario) = request.command else {
            throw OfflineWriterError.wrongCommand
        }
        self.ordinal = ordinal
        requestID = request.requestID
        sessionID = request.sessionID
        sequence = request.sequence
        self.scenario = scenario
        digest = request.operationDigest()
        originalSnapshot = "synthetic-baseline-v1"
        phase = .prepared
    }

    var valid: Bool {
        guard sequence > 0, originalSnapshot == "synthetic-baseline-v1",
              let request = try? OfflineIPCRequest(requestID: requestID, sessionID: sessionID,
                nonce: String(repeating: "0", count: 64), sequence: sequence,
                command: .mockOperation(scenario)),
              digest == request.operationDigest() else { return false }
        switch phase {
        case .idle: return false
        case .prepared, .dispatched, .abortedBeforeDispatch:
            return acknowledgement == nil && readback == nil
        case .acknowledged: return acknowledgement == true && readback == nil
        case .verified: return acknowledgement == true && readback == true
        case .reviewRequired: return true
        }
    }
}

private struct OfflineCheckpoint: Codable {
    let storeID: UUID
    var entries: [OfflineDurableEntry]
}

private struct OfflineCheckpointEnvelope: Codable {
    let schemaVersion: Int
    let checkpoint: OfflineCheckpoint
    let checksum: Data
}

// Owner-private; caller serializes every use under coordinator lock.
// Existing PrivateFileStorage enforces current UID, modes and atomic rename.
// Explicit reopen never creates missing state. No same-UID adversary defense.
final class OfflineTransactionStore {
    static let filename = "offline-transactions.json"
    static let maxBytes = 256 * 1024
    private let ownership: FixtureDirectoryAdvisoryLock
    private let storage: PrivateFileStorage
    private let faultAt: OfflineWriterPhase?
    private var record: OfflineCheckpoint
    private var confirmedBytes: Data
    private(set) var faultLatched = false

    var entries: [OfflineDurableEntry] { record.entries }

    init(directory: URL, expectedStoreID: UUID, mode: OfflineStoreMode,
         faultAt: OfflineWriterPhase? = nil) throws {
        self.faultAt = faultAt
        do {
            ownership = try FixtureDirectoryAdvisoryLock(directoryURL: directory,
                filename: ".offline-transactions.lock")
            storage = try PrivateFileStorage(directoryURL: directory)
            let existing = try storage.readFile(Self.filename, maximumBytes: Self.maxBytes)
            switch mode {
            case .provisionNew:
                guard existing == nil else { throw OfflineWriterError.storageFailure }
                let initial = OfflineCheckpoint(storeID: expectedStoreID, entries: [])
                let data = try Self.encode(initial)
                try storage.atomicWrite(data, name: Self.filename)
                record = initial
                confirmedBytes = data
            case .reopenExisting:
                guard let data = existing else { throw OfflineWriterError.storageFailure }
                let decoded = try Self.decode(data)
                guard decoded.storeID == expectedStoreID else { throw OfflineWriterError.storageFailure }
                record = decoded
                confirmedBytes = data
            }
        } catch FixtureDirectoryLockError.ownerBusy {
            throw OfflineWriterError.ownerBusy
        } catch {
            throw OfflineWriterError.storageFailure
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func encode(_ record: OfflineCheckpoint) throws -> Data {
        guard record.entries.count <= OfflineSingleWriterCoordinator.maximumAdmissions else {
            throw OfflineWriterError.storageFailure
        }
        var ids = Set<UUID>()
        var lastSequences: [UUID: UInt64] = [:]
        for (index, entry) in record.entries.enumerated() {
            guard entry.ordinal == index + 1, ids.insert(entry.requestID).inserted,
                  entry.valid, entry.terminal || index == record.entries.count - 1,
                  entry.sequence > (lastSequences[entry.sessionID] ?? 0) else {
                throw OfflineWriterError.storageFailure
            }
            // Read-only requests may cause gaps; mutation sequences for the
            // same session must nevertheless increase strictly.
            lastSequences[entry.sessionID] = entry.sequence
        }
        let checksum = Data(SHA256.hash(data: try encoder().encode(record)))
        let bytes = try encoder().encode(OfflineCheckpointEnvelope(
            schemaVersion: 1, checkpoint: record, checksum: checksum))
        guard bytes.count <= maxBytes else { throw OfflineWriterError.storageFailure }
        return bytes
    }

    private static func decode(_ bytes: Data) throws -> OfflineCheckpoint {
        let envelope = try JSONDecoder().decode(OfflineCheckpointEnvelope.self, from: bytes)
        // Exact re-encoding rejects unknown fields, duplicate keys and
        // noncanonical representations as well as checksum/schema errors.
        guard envelope.schemaVersion == 1, bytes == (try encode(envelope.checkpoint)) else {
            throw OfflineWriterError.storageFailure
        }
        return envelope.checkpoint
    }

    // Read only, under the coordinator lock. Never trust cached historical
    // results if the currently visible checkpoint is missing or changed.
    // The coarse result contains no persisted identifiers or evidence values.
    func historyResult(for operationID: UUID) throws -> OfflineIPCResult {
        guard !faultLatched else { throw OfflineWriterError.storageFailure }
        do {
            guard try storage.readFile(Self.filename, maximumBytes: Self.maxBytes) == confirmedBytes else {
                throw OfflineWriterError.storageFailure
            }
            guard let entry = record.entries.first(where: { $0.requestID == operationID }) else {
                return .unavailable
            }
            return entry.terminal ? .syntheticHistory : .reviewRequired
        } catch {
            faultLatched = true
            throw OfflineWriterError.storageFailure
        }
    }

    func append(_ request: OfflineIPCRequest) throws {
        var next = record
        guard next.entries.last?.terminal != false else { throw OfflineWriterError.reviewRequired }
        let entry = try OfflineDurableEntry(request: request, ordinal: next.entries.count + 1)
        next.entries.append(entry)
        try save(next, phase: .prepared)
    }

    func transition(requestID: UUID, phase: OfflineWriterPhase,
                    acknowledgement: Bool?, readback: Bool?) throws {
        var next = record
        guard var entry = next.entries.last, entry.requestID == requestID, !entry.terminal else {
            throw OfflineWriterError.storageFailure
        }
        let allowed: Bool
        switch (entry.phase, phase) {
        case (.prepared, .dispatched), (.prepared, .abortedBeforeDispatch),
             (.dispatched, .acknowledged), (.dispatched, .reviewRequired),
             (.acknowledged, .verified), (.acknowledged, .reviewRequired),
             (.reviewRequired, .reviewRequired):
            allowed = true
        default: allowed = false
        }
        guard allowed,
              entry.acknowledgement == nil || entry.acknowledgement == acknowledgement,
              entry.readback == nil || entry.readback == readback else {
            throw OfflineWriterError.storageFailure
        }
        entry.phase = phase
        entry.acknowledgement = acknowledgement
        entry.readback = readback
        next.entries[next.entries.count - 1] = entry
        try save(next, phase: phase)
    }

    private func save(_ next: OfflineCheckpoint, phase: OfflineWriterPhase) throws {
        guard !faultLatched else { throw OfflineWriterError.storageFailure }
        do {
            // Detect missing or externally changed checkpoint before writing.
            // This is a best-effort check, not protection against racing UID.
            guard try storage.readFile(Self.filename, maximumBytes: Self.maxBytes) == confirmedBytes
            else { throw OfflineWriterError.storageFailure }
            let bytes = try Self.encode(next)
            try storage.atomicWrite(bytes, name: Self.filename,
                                    simulateDirectorySyncFailure: faultAt == phase)
            record = next
            confirmedBytes = bytes
        } catch {
            faultLatched = true
            throw OfflineWriterError.storageFailure
        }
    }
}
#endif

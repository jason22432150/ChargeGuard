#if os(macOS)
import Foundation
import CryptoKit
import ChargeGuardIPC

public struct RequestReplayLedgerStatus: Encodable, Sendable {
    public let ledgerID: UUID
    public let sessionID: UUID
    public let sessionGeneration: UInt64
    public let lastSequence: UInt64
    public let acceptedCount: Int
    public let fixtureAdvisoryLockHeld: Bool
    // If true, counts describe the last confirmed in-memory checkpoint only.
    // The disk may contain a newer record after an uncertain commit.
    public let storageFaultLatched: Bool
    public let simulationOnly = true
    public let productionAvailable = false
    public let physicalMachineVerified = false
    public let executionAuthorized = false
}

private struct RequestReplayLedgerEntry: Codable {
    let requestID: UUID
    let sessionID: UUID
    let sequence: UInt64
    let command: IPCCommand
    let acceptedAt: TimeInterval
}

private struct RequestReplayLedgerRecord: Codable {
    let ledgerID: UUID
    let hostBinding: NativeHostBinding
    var sessionID: UUID
    var sessionGeneration: UInt64
    var lastSequence: UInt64
    var entries: [RequestReplayLedgerEntry]
}

private enum RequestReplayLedgerCodec {
    static let maximumBytes = 256 * 1024

    private struct Envelope: Codable {
        let schemaVersion: Int
        let record: RequestReplayLedgerRecord
        let checksum: String
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func checksum(_ record: RequestReplayLedgerRecord) throws -> String {
        SHA256.hash(data: try encoder().encode(record))
            .map { String(format: "%02x", Int($0)) }.joined()
    }

    static func encode(_ record: RequestReplayLedgerRecord) throws -> Data {
        guard valid(record) else { throw RequestReplayAdmissionError.storageFailure }
        let data = try encoder().encode(Envelope(schemaVersion: 1, record: record,
                                                 checksum: checksum(record)))
        guard data.count <= maximumBytes else {
            throw RequestReplayAdmissionError.storageFailure
        }
        return data
    }

    static func decode(_ data: Data) throws -> RequestReplayLedgerRecord {
        guard data.count <= maximumBytes else {
            throw RequestReplayAdmissionError.storageFailure
        }
        struct Header: Decodable { let schemaVersion: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data),
              header.schemaVersion == 1,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.checksum == (try? checksum(envelope.record)),
              data == (try? encode(envelope.record)),
              valid(envelope.record) else {
            throw RequestReplayAdmissionError.storageFailure
        }
        return envelope.record
    }

    private static func validHost(_ host: NativeHostBinding) -> Bool {
        guard let rebuilt = NativeHostBinding(model: host.model,
            architecture: host.architecture, osVersion: host.osVersion,
            osBuild: host.osBuild, firmwareVersion: host.firmwareVersion) else {
            return false
        }
        return rebuilt == host
    }

    private static func valid(_ record: RequestReplayLedgerRecord) -> Bool {
        guard validHost(record.hostBinding), record.sessionGeneration > 0,
              record.entries.count <= DurableRequestReplayLedger.maximumEntries else {
            return false
        }
        var requestIDs = Set<UUID>()
        var lastSequence: UInt64 = 0
        var lastTimes: [UUID: TimeInterval] = [:]
        for entry in record.entries {
            guard requestIDs.insert(entry.requestID).inserted,
                  lastSequence < UInt64.max,
                  entry.sequence == lastSequence + 1,
                  entry.acceptedAt.isFinite, entry.acceptedAt >= 0 else {
                return false
            }
            if let previous = lastTimes[entry.sessionID], entry.acceptedAt < previous {
                return false
            }
            lastTimes[entry.sessionID] = entry.acceptedAt
            lastSequence = entry.sequence
        }
        return record.lastSequence == lastSequence
    }
}

private final class RequestReplayLedgerStore {
    private static let filename = "request-replay-ledger.json"
    private let storage: PrivateFileStorage

    init(directoryURL: URL) throws {
        do {
            storage = try PrivateFileStorage(directoryURL: directoryURL)
        } catch {
            throw RequestReplayAdmissionError.storageFailure
        }
    }

    func load() throws -> RequestReplayLedgerRecord? {
        do {
            let data = try storage.readFile(Self.filename,
                maximumBytes: RequestReplayLedgerCodec.maximumBytes)
            return try data.map(RequestReplayLedgerCodec.decode)
        } catch let error as RequestReplayAdmissionError {
            throw error
        } catch {
            throw RequestReplayAdmissionError.storageFailure
        }
    }

    func save(_ record: RequestReplayLedgerRecord,
              simulateDirectorySyncFailure: Bool = false) throws {
        do {
            try storage.atomicWrite(RequestReplayLedgerCodec.encode(record), name: Self.filename,
                                    simulateDirectorySyncFailure: simulateDirectorySyncFailure)
        } catch {
            throw RequestReplayAdmissionError.storageFailure
        }
    }
}

// Fixture-only durable replay ledger. Its logical sequence is not a hardware
// monotonic counter and its session ID is not an authenticated XPC credential.
public final class DurableRequestReplayLedger: RequestReplayAdmission, @unchecked Sendable {
    public static let maximumEntries = 256
    private let lock = NSLock()
    private let ownershipLock: FixtureDirectoryAdvisoryLock
    private let store: RequestReplayLedgerStore
    private let simulationAllowed: Bool
    private var record: RequestReplayLedgerRecord
    private var lastNow: TimeInterval?
    private var clockFault = false
    private var storageFault = false
    private let simulateAdmissionDirectorySyncFailure: Bool

    public convenience init(directoryURL: URL, hostBinding: NativeHostBinding,
                            simulationAllowed: Bool = false) throws {
        try self.init(directoryURL: directoryURL, hostBinding: hostBinding,
                      simulationAllowed: simulationAllowed,
                      simulateAdmissionDirectorySyncFailure: false)
    }

    // Internal fixture-test seam: only admission, never initialization, can
    // inject an uncertain commit after the actual rename. No IPC control.
    internal init(directoryURL: URL, hostBinding: NativeHostBinding,
                  simulationAllowed: Bool,
                  simulateAdmissionDirectorySyncFailure: Bool) throws {
        guard simulationAllowed else {
            throw RequestReplayAdmissionError.simulationRequired
        }

        let acquiredLock: FixtureDirectoryAdvisoryLock
        do {
            acquiredLock = try FixtureDirectoryAdvisoryLock(
                directoryURL: directoryURL, filename: ".request-replay-ledger.lock")
        } catch FixtureDirectoryLockError.ownerBusy {
            throw RequestReplayAdmissionError.ownerBusy
        } catch {
            throw RequestReplayAdmissionError.storageFailure
        }

        let openedStore: RequestReplayLedgerStore
        do {
            openedStore = try RequestReplayLedgerStore(directoryURL: directoryURL)
        } catch {
            throw RequestReplayAdmissionError.storageFailure
        }

        let nextRecord: RequestReplayLedgerRecord
        do {
            if let existing = try openedStore.load() {
                guard existing.hostBinding == hostBinding else {
                    throw RequestReplayAdmissionError.hostMismatch
                }
                guard existing.sessionGeneration < UInt64.max else {
                    throw RequestReplayAdmissionError.storageFailure
                }
                var resumed = existing
                resumed.sessionGeneration += 1
                resumed.sessionID = UUID()
                try openedStore.save(resumed)
                nextRecord = resumed
            } else {
                let initial = RequestReplayLedgerRecord(
                    ledgerID: UUID(), hostBinding: hostBinding, sessionID: UUID(),
                    sessionGeneration: 1, lastSequence: 0, entries: [])
                try openedStore.save(initial)
                nextRecord = initial
            }
        } catch let error as RequestReplayAdmissionError {
            throw error
        } catch {
            throw RequestReplayAdmissionError.storageFailure
        }

        ownershipLock = acquiredLock
        store = openedStore
        self.simulationAllowed = simulationAllowed
        self.simulateAdmissionDirectorySyncFailure = simulateAdmissionDirectorySyncFailure
        record = nextRecord
    }

    public func status() -> RequestReplayLedgerStatus {
        lock.lock()
        defer { lock.unlock() }
        return .init(ledgerID: record.ledgerID, sessionID: record.sessionID,
                     sessionGeneration: record.sessionGeneration,
                     lastSequence: record.lastSequence, acceptedCount: record.entries.count,
                     fixtureAdvisoryLockHeld: ownershipLock.isHeld,
                     storageFaultLatched: storageFault)
    }

    public func admit(requestID: UUID, command: IPCCommand,
                      now: TimeInterval) throws -> RequestReplayReceipt {
        lock.lock()
        defer { lock.unlock() }

        guard simulationAllowed else {
            throw RequestReplayAdmissionError.simulationRequired
        }
        // Latch at the shared owner, not just at a caller's security gate.
        // Even a new gate or direct caller cannot overwrite uncertain state.
        guard !storageFault else {
            throw RequestReplayAdmissionError.storageFailure
        }
        guard !clockFault, now.isFinite, now >= 0, lastNow.map({ now >= $0 }) ?? true else {
            clockFault = true
            throw RequestReplayAdmissionError.invalidClock
        }
        lastNow = now

        guard !record.entries.contains(where: { $0.requestID == requestID }) else {
            throw RequestReplayAdmissionError.replayedRequest
        }
        guard record.entries.count < Self.maximumEntries,
              record.lastSequence < UInt64.max else {
            throw RequestReplayAdmissionError.capacityExceeded
        }

        let sequence = record.lastSequence + 1
        let entry = RequestReplayLedgerEntry(requestID: requestID,
            sessionID: record.sessionID, sequence: sequence, command: command,
            acceptedAt: now)
        var next = record
        next.entries.append(entry)
        next.lastSequence = sequence

        // Durable checkpoint first; consumers may dispatch only after this succeeds.
        do {
            try store.save(next,
                           simulateDirectorySyncFailure: simulateAdmissionDirectorySyncFailure)
        } catch {
            storageFault = true
            throw RequestReplayAdmissionError.storageFailure
        }
        record = next
        return RequestReplayReceipt(sessionID: record.sessionID, sequence: sequence)
    }
}
#endif

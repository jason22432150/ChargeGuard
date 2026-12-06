#if os(macOS)
import Foundation
import CryptoKit

public enum NativeHostArchitecture: String, Codable, Sendable {
    case arm64, x86_64, unknown
}

public enum NativeRestorationPhase: String, Codable, Sendable {
    case captured, applyPrepared, applied, restorePrepared, restored, conflict
}

public enum NativeRestorationConflict: String, Codable, Sendable {
    case hostIdentityChanged
    case stateChangedBeforeApply
    case applyReadbackMismatch
    case externalStateChanged
    case restoreReadbackMismatch
    case staleObservation
}

public enum NativeRestorationError: Error, Equatable, Sendable {
    case simulationRequired, reviewRequired, operationPending, invalidTransition
    case invalidSnapshot, invalidState, invalidClock, staleObservation
    case conflict, integrityFailure, unsupportedVersion, storageFailure
}

public struct NativeLimitPreferenceState: Codable, Equatable, Sendable {
    // nil means the preference key was absent. Preserve absence separately from false.
    public let featureEnabled: Bool?
    public let targetPercent: Int?

    public init?(featureEnabled: Bool?, targetPercent: Int?) {
        guard targetPercent.map({ (1...100).contains($0) }) ?? true,
              featureEnabled != true || targetPercent != nil else { return nil }
        self.featureEnabled = featureEnabled
        self.targetPercent = targetPercent
    }

    fileprivate var isValid: Bool {
        (targetPercent.map { (1...100).contains($0) } ?? true) &&
            (featureEnabled != true || targetPercent != nil)
    }
}

public struct NativeHostBinding: Codable, Equatable, Sendable {
    public let model: String
    public let architecture: NativeHostArchitecture
    public let osVersion: String
    public let osBuild: String
    public let firmwareVersion: String

    public init?(model: String, architecture: NativeHostArchitecture, osVersion: String,
                 osBuild: String, firmwareVersion: String) {
        guard Self.valid(model, maximum: 64, allowSpace: false),
              architecture != .unknown,
              Self.valid(osVersion, maximum: 32, allowSpace: false),
              Self.valid(osBuild, maximum: 64, allowSpace: false),
              Self.valid(firmwareVersion, maximum: 128, allowSpace: true) else { return nil }
        self.model = model
        self.architecture = architecture
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.firmwareVersion = firmwareVersion
    }

    fileprivate var isValid: Bool {
        Self.valid(model, maximum: 64, allowSpace: false) &&
            architecture != .unknown &&
            Self.valid(osVersion, maximum: 32, allowSpace: false) &&
            Self.valid(osBuild, maximum: 64, allowSpace: false) &&
            Self.valid(firmwareVersion, maximum: 128, allowSpace: true)
    }

    private static func valid(_ value: String, maximum: Int, allowSpace: Bool) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maximum else { return false }
        return value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) ||
            (97...122).contains(byte) || [44, 45, 46, 95].contains(byte) ||
            (allowSpace && [32, 40, 41, 47, 58, 126].contains(byte))
        }
    }
}

public struct NativeStateSnapshot: Codable, Equatable, Sendable {
    public let id: UUID
    public let host: NativeHostBinding
    public let originalState: NativeLimitPreferenceState
    public let capturedAt: TimeInterval
    public let backendID: String
    public let backendRevision: String
}

public struct NativeRestorationRecord: Codable, Equatable, Sendable {
    public let snapshot: NativeStateSnapshot
    public fileprivate(set) var phase: NativeRestorationPhase
    public fileprivate(set) var expectedCurrentState: NativeLimitPreferenceState
    public fileprivate(set) var desiredState: NativeLimitPreferenceState
    public fileprivate(set) var appliedState: NativeLimitPreferenceState?
    public let capturedAt: TimeInterval
    public fileprivate(set) var updatedAt: TimeInterval
    public fileprivate(set) var lastObservedAt: TimeInterval
    public fileprivate(set) var conflict: NativeRestorationConflict?
}

public struct NativeRestorationStatus: Encodable, Sendable {
    public let record: NativeRestorationRecord?
    public let reviewRequired: Bool
    public let simulated = true
    public let automaticRecoveryAvailable = false
    public let physicalMachineVerified = false
    public let executionAuthorized = false
}

private enum NativeRestorationCodec {
    static let maximumBytes = 32 * 1024

    private struct Envelope: Codable {
        let schemaVersion: Int
        let record: NativeRestorationRecord
        let checksum: String
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func checksum(_ record: NativeRestorationRecord) throws -> String {
        SHA256.hash(data: try encoder().encode(record))
            .map { String(format: "%02x", Int($0)) }.joined()
    }

    static func encode(_ record: NativeRestorationRecord) throws -> Data {
        guard valid(record) else { throw NativeRestorationError.invalidSnapshot }
        return try encoder().encode(Envelope(schemaVersion: 1, record: record,
                                             checksum: checksum(record)))
    }

    static func decode(_ data: Data) throws -> NativeRestorationRecord {
        guard data.count <= maximumBytes else { throw NativeRestorationError.integrityFailure }
        struct Header: Decodable { let schemaVersion: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else {
            throw NativeRestorationError.integrityFailure
        }
        guard header.schemaVersion == 1 else { throw NativeRestorationError.unsupportedVersion }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.checksum == (try? checksum(envelope.record)),
              data == (try? encode(envelope.record)),
              valid(envelope.record) else {
            throw NativeRestorationError.integrityFailure
        }
        return envelope.record
    }

    private static func valid(_ record: NativeRestorationRecord) -> Bool {
        let snapshot = record.snapshot
        guard snapshot.host.isValid, snapshot.originalState.isValid,
              snapshot.capturedAt.isFinite, snapshot.capturedAt >= 0,
              record.capturedAt == snapshot.capturedAt,
              record.updatedAt.isFinite, record.updatedAt >= record.capturedAt,
              record.lastObservedAt.isFinite, record.lastObservedAt >= record.capturedAt,
              record.expectedCurrentState.isValid, record.desiredState.isValid,
              record.appliedState?.isValid ?? true,
              snapshot.backendID == "mock-native-charge-limit",
              snapshot.backendRevision == "CG-P08-003-mock-v1" else { return false }
        switch record.phase {
        case .captured:
            return record.appliedState == nil &&
                record.expectedCurrentState == snapshot.originalState &&
                record.desiredState == snapshot.originalState && record.conflict == nil &&
                record.updatedAt == record.capturedAt
        case .applyPrepared:
            return record.appliedState != nil &&
                record.expectedCurrentState == snapshot.originalState &&
                record.desiredState == record.appliedState && record.conflict == nil
        case .applied:
            return record.appliedState != nil &&
                record.expectedCurrentState == record.appliedState &&
                record.desiredState == record.appliedState && record.conflict == nil
        case .restorePrepared:
            return record.appliedState != nil &&
                record.expectedCurrentState == record.appliedState &&
                record.desiredState == snapshot.originalState && record.conflict == nil
        case .restored:
            return record.appliedState != nil &&
                record.expectedCurrentState == snapshot.originalState &&
                record.desiredState == snapshot.originalState && record.conflict == nil
        case .conflict:
            return record.conflict != nil
        }
    }
}

private final class NativeRestorationStore {
    private static let filename = "native-restoration.json"
    private let storage: PrivateFileStorage

    init(directoryURL: URL) throws {
        storage = try PrivateFileStorage(directoryURL: directoryURL)
    }

    func load() throws -> NativeRestorationRecord? {
        let data = try storage.readFile(Self.filename, maximumBytes: NativeRestorationCodec.maximumBytes)
        return try data.map(NativeRestorationCodec.decode)
    }

    func save(_ record: NativeRestorationRecord) throws {
        try storage.atomicWrite(NativeRestorationCodec.encode(record), name: Self.filename)
    }
}

// Fixture-only state machine. It accepts caller-supplied mock values and has
// no PowerUI, SMC, IOKit writer, native preferences, or production executor.
public final class NativeRestorationCoordinator {
    public static let observationWindow: TimeInterval = 10
    private let lock = NSLock()
    private let store: NativeRestorationStore
    private let simulationAllowed: Bool
    private var record: NativeRestorationRecord?
    private var reviewRequired: Bool
    private var lastNow: TimeInterval?

    public init(directoryURL: URL, simulationAllowed: Bool = false) throws {
        store = try NativeRestorationStore(directoryURL: directoryURL)
        self.simulationAllowed = simulationAllowed
        record = try store.load()
        // Any unfinished snapshot after process restart is review-only.
        reviewRequired = record.map { $0.phase != .restored } ?? false
    }

    public func status() -> NativeRestorationStatus {
        lock.lock()
        defer { lock.unlock() }
        return .init(record: record, reviewRequired: reviewRequired)
    }

    private func check(_ now: TimeInterval) throws {
        guard simulationAllowed else { throw NativeRestorationError.simulationRequired }
        guard !reviewRequired else { throw NativeRestorationError.reviewRequired }
        guard now.isFinite, now >= 0, lastNow.map({ now >= $0 }) ?? true else {
            reviewRequired = true
            throw NativeRestorationError.invalidClock
        }
        lastNow = now
        do {
            guard try store.load() == record else {
                reviewRequired = true
                throw NativeRestorationError.integrityFailure
            }
        } catch let error as NativeRestorationError {
            reviewRequired = true
            throw error
        } catch {
            reviewRequired = true
            throw NativeRestorationError.storageFailure
        }
    }

    private func persist(_ next: NativeRestorationRecord) throws -> NativeRestorationRecord {
        do {
            try store.save(next)
            record = next
            return next
        } catch {
            reviewRequired = true
            throw NativeRestorationError.storageFailure
        }
    }

    private func requireRecord(_ id: UUID, phase: NativeRestorationPhase) throws -> NativeRestorationRecord {
        guard let current = record, current.snapshot.id == id, current.phase == phase else {
            throw NativeRestorationError.invalidTransition
        }
        return current
    }

    private func validateHost(_ host: NativeHostBinding, _ current: NativeRestorationRecord,
                              now: TimeInterval, acquiredAt: TimeInterval) throws {
        guard host == current.snapshot.host else {
            try latch(.hostIdentityChanged, acquiredAt: acquiredAt, now: now)
        }
        guard acquiredAt.isFinite, acquiredAt > current.lastObservedAt,
              acquiredAt <= now, now - acquiredAt < Self.observationWindow else {
            try latch(.staleObservation, acquiredAt: acquiredAt, now: now)
        }
    }

    private func latch(_ reason: NativeRestorationConflict, acquiredAt: TimeInterval,
                       now: TimeInterval) throws -> Never {
        guard var current = record else {
            reviewRequired = true
            throw NativeRestorationError.invalidSnapshot
        }
        current.phase = .conflict
        current.conflict = reason
        current.updatedAt = now
        if acquiredAt.isFinite, acquiredAt >= current.lastObservedAt, acquiredAt <= now {
            current.lastObservedAt = acquiredAt
        }
        _ = try persist(current)
        reviewRequired = true
        throw NativeRestorationError.conflict
    }

    public func capture(host: NativeHostBinding, originalState: NativeLimitPreferenceState,
                        now: TimeInterval) throws -> NativeStateSnapshot {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        guard host.isValid, originalState.isValid else { throw NativeRestorationError.invalidSnapshot }
        guard record == nil || record?.phase == .restored else {
            throw NativeRestorationError.operationPending
        }
        let snapshot = NativeStateSnapshot(id: UUID(), host: host, originalState: originalState,
            capturedAt: now, backendID: "mock-native-charge-limit",
            backendRevision: "CG-P08-003-mock-v1")
        let next = NativeRestorationRecord(snapshot: snapshot, phase: .captured,
            expectedCurrentState: originalState, desiredState: originalState, appliedState: nil,
            capturedAt: now, updatedAt: now, lastObservedAt: now, conflict: nil)
        _ = try persist(next)
        return snapshot
    }

    @discardableResult
    public func prepareApply(snapshotID: UUID, targetState: NativeLimitPreferenceState,
                             observedCurrentState: NativeLimitPreferenceState,
                             host: NativeHostBinding, acquiredAt: TimeInterval,
                             now: TimeInterval) throws -> NativeRestorationRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        var current = try requireRecord(snapshotID, phase: .captured)
        guard targetState.isValid, targetState != current.snapshot.originalState else {
            throw NativeRestorationError.invalidState
        }
        try validateHost(host, current, now: now, acquiredAt: acquiredAt)
        guard observedCurrentState == current.expectedCurrentState else {
            try latch(.stateChangedBeforeApply, acquiredAt: acquiredAt, now: now)
        }
        current.phase = .applyPrepared
        current.appliedState = targetState
        current.desiredState = targetState
        current.updatedAt = now
        current.lastObservedAt = acquiredAt
        return try persist(current)
    }

    @discardableResult
    public func confirmApply(snapshotID: UUID, observedState: NativeLimitPreferenceState,
                             host: NativeHostBinding, acquiredAt: TimeInterval,
                             now: TimeInterval) throws -> NativeRestorationRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        var current = try requireRecord(snapshotID, phase: .applyPrepared)
        try validateHost(host, current, now: now, acquiredAt: acquiredAt)
        guard observedState == current.desiredState else {
            try latch(.applyReadbackMismatch, acquiredAt: acquiredAt, now: now)
        }
        current.phase = .applied
        current.expectedCurrentState = observedState
        current.desiredState = observedState
        current.updatedAt = now
        current.lastObservedAt = acquiredAt
        return try persist(current)
    }

    @discardableResult
    public func observeCurrent(snapshotID: UUID, observedState: NativeLimitPreferenceState,
                               host: NativeHostBinding, acquiredAt: TimeInterval,
                               now: TimeInterval) throws -> NativeRestorationRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        var current = try requireRecord(snapshotID, phase: .applied)
        try validateHost(host, current, now: now, acquiredAt: acquiredAt)
        guard observedState == current.expectedCurrentState else {
            try latch(.externalStateChanged, acquiredAt: acquiredAt, now: now)
        }
        current.lastObservedAt = acquiredAt
        return try persist(current)
    }

    @discardableResult
    public func prepareRestore(snapshotID: UUID, observedCurrentState: NativeLimitPreferenceState,
                               host: NativeHostBinding, acquiredAt: TimeInterval,
                               now: TimeInterval) throws -> NativeRestorationRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        var current = try requireRecord(snapshotID, phase: .applied)
        try validateHost(host, current, now: now, acquiredAt: acquiredAt)
        guard observedCurrentState == current.expectedCurrentState else {
            try latch(.externalStateChanged, acquiredAt: acquiredAt, now: now)
        }
        current.phase = .restorePrepared
        current.desiredState = current.snapshot.originalState
        current.updatedAt = now
        current.lastObservedAt = acquiredAt
        return try persist(current)
    }

    @discardableResult
    public func confirmRestore(snapshotID: UUID, observedState: NativeLimitPreferenceState,
                               host: NativeHostBinding, acquiredAt: TimeInterval,
                               now: TimeInterval) throws -> NativeRestorationRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        var current = try requireRecord(snapshotID, phase: .restorePrepared)
        try validateHost(host, current, now: now, acquiredAt: acquiredAt)
        guard observedState == current.desiredState else {
            try latch(.restoreReadbackMismatch, acquiredAt: acquiredAt, now: now)
        }
        current.phase = .restored
        current.expectedCurrentState = observedState
        current.desiredState = observedState
        current.updatedAt = now
        current.lastObservedAt = acquiredAt
        current.conflict = nil
        return try persist(current)
    }
}
#endif

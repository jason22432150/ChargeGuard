#if os(macOS)
import Foundation
import CryptoKit
import Darwin

public enum NativeTargetSessionPhase: String, Codable, Sendable {
    case captured
    case registrationPrepared
    case registrationAcknowledged
    case applied
    case restorationPrepared
    case restorationAcknowledged
    case restored
    case reviewRequired
}

public enum NativeTargetSessionFailure: String, Codable, Sendable {
    case adapterRejected
    case adapterIdentityMismatch
    case acknowledgementMismatch
    case readbackMismatch
    case externalStateChanged
    case registrationUnknown
    case checkpointMismatch
}

public enum NativeTargetSessionError: Error, Equatable, Sendable {
    case simulationRequired
    case reviewRequired
    case invalidTransition
    case invalidTarget
    case adapterUnavailable
    case registrationUnknown
    case acknowledgementMismatch
    case readbackMismatch
    case staleObservation
    case storageFailure
    case ownerBusy
}

public struct NativeTargetAcknowledgementEvidence: Codable, Equatable, Sendable {
    public let operation: String
    public let status: String
    public let requestedState: NativeLimitPreferenceState
    public let acknowledgedAt: TimeInterval
    public let sequence: Int
    public let backendID: String
    public let backendRevision: String
    public let source: String
    public let executionAuthorized: Bool

    fileprivate init(_ acknowledgement: NativeTargetAcknowledgement) {
        operation = acknowledgement.operation.rawValue
        status = acknowledgement.status.rawValue
        requestedState = acknowledgement.requestedState
        acknowledgedAt = acknowledgement.acknowledgedAt
        sequence = acknowledgement.sequence
        backendID = acknowledgement.backendID
        backendRevision = acknowledgement.backendRevision
        source = acknowledgement.source.rawValue
        executionAuthorized = acknowledgement.executionAuthorized
    }
}

public struct NativeTargetSessionRecord: Codable, Equatable, Sendable {
    public let snapshotID: UUID
    public let ownerSessionID: UUID
    public let host: NativeHostBinding
    public let adapterID: String
    public let adapterRevision: String
    public let adapterSource: String
    public let originalState: NativeLimitPreferenceState
    public let originalRegistration: String
    public let initialSequence: Int
    public let createdAt: TimeInterval
    public fileprivate(set) var targetState: NativeLimitPreferenceState?
    public fileprivate(set) var phase: NativeTargetSessionPhase
    public fileprivate(set) var acknowledgement: NativeTargetAcknowledgementEvidence?
    public fileprivate(set) var lastReadbackSequence: Int?
    public fileprivate(set) var updatedAt: TimeInterval
    public fileprivate(set) var failure: NativeTargetSessionFailure?

    fileprivate init(snapshotID: UUID, ownerSessionID: UUID, host: NativeHostBinding,
                     adapterID: String, adapterRevision: String, adapterSource: String,
                     originalState: NativeLimitPreferenceState, originalRegistration: String,
                     initialSequence: Int, createdAt: TimeInterval) {
        self.snapshotID = snapshotID
        self.ownerSessionID = ownerSessionID
        self.host = host
        self.adapterID = adapterID
        self.adapterRevision = adapterRevision
        self.adapterSource = adapterSource
        self.originalState = originalState
        self.originalRegistration = originalRegistration
        self.initialSequence = initialSequence
        self.createdAt = createdAt
        targetState = nil
        phase = .captured
        acknowledgement = nil
        lastReadbackSequence = nil
        updatedAt = createdAt
        failure = nil
    }
}

public struct NativeTargetSessionStatus: Encodable, Sendable {
    public let record: NativeTargetSessionRecord?
    public let reviewRequired: Bool
    public let ownerSessionID: UUID?
    public let simulationOnly = true
    public let fixtureAdvisoryLockHeld: Bool
    public let crossProcessOwnershipEnforced = false
    public let productionAdapterAvailable = false
    public let physicalMachineVerified = false
    public let executionAuthorized = false

    fileprivate init(record: NativeTargetSessionRecord?, reviewRequired: Bool,
                      fixtureAdvisoryLockHeld: Bool) {
        self.record = record
        self.reviewRequired = reviewRequired
        self.fixtureAdvisoryLockHeld = fixtureAdvisoryLockHeld
        ownerSessionID = record?.ownerSessionID
    }
}

private enum NativeTargetSessionCodec {
    static let maximumBytes = 16 * 1024

    private struct Envelope: Codable {
        let schemaVersion: Int
        let record: NativeTargetSessionRecord
        let checksum: String
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func checksum(_ record: NativeTargetSessionRecord) throws -> String {
        SHA256.hash(data: try encoder().encode(record))
            .map { String(format: "%02x", Int($0)) }.joined()
    }

    static func encode(_ record: NativeTargetSessionRecord) throws -> Data {
        guard valid(record) else { throw NativeTargetSessionError.storageFailure }
        return try encoder().encode(Envelope(schemaVersion: 1, record: record,
                                             checksum: checksum(record)))
    }

    static func decode(_ data: Data) throws -> NativeTargetSessionRecord {
        guard data.count <= maximumBytes else { throw NativeTargetSessionError.storageFailure }
        struct Header: Decodable { let schemaVersion: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else {
            throw NativeTargetSessionError.storageFailure
        }
        guard header.schemaVersion == 1 else { throw NativeTargetSessionError.storageFailure }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.checksum == (try? checksum(envelope.record)),
              data == (try? encode(envelope.record)),
              valid(envelope.record) else {
            throw NativeTargetSessionError.storageFailure
        }
        return envelope.record
    }

    private static func validState(_ state: NativeLimitPreferenceState) -> Bool {
        guard let rebuilt = NativeLimitPreferenceState(featureEnabled: state.featureEnabled,
                                                       targetPercent: state.targetPercent) else {
            return false
        }
        return rebuilt == state
    }

    private static func validHost(_ host: NativeHostBinding) -> Bool {
        guard let rebuilt = NativeHostBinding(model: host.model, architecture: host.architecture,
            osVersion: host.osVersion, osBuild: host.osBuild,
            firmwareVersion: host.firmwareVersion) else { return false }
        return rebuilt == host
    }

    private static func valid(_ record: NativeTargetSessionRecord) -> Bool {
        guard validHost(record.host), validState(record.originalState),
              record.adapterID == "mock-poweruiagent-native-target",
              record.adapterRevision == "CG-P08-006-mock-v1",
              record.adapterSource == NativeTargetAdapterSource.mock.rawValue,
              record.originalRegistration != NativeTargetRegistrationState.unknown.rawValue,
              record.originalRegistration == NativeTargetRegistrationState.registered.rawValue ||
                record.originalRegistration == NativeTargetRegistrationState.notRegistered.rawValue,
              record.initialSequence >= 0,
              record.createdAt.isFinite, record.createdAt >= 0,
              record.updatedAt.isFinite, record.updatedAt >= record.createdAt else {
            return false
        }

        if let target = record.targetState {
            guard validState(target), target.featureEnabled == true,
                  let percent = target.targetPercent,
                  MockNativeTargetAdapter.supportedTargetRange.contains(percent) else {
                return false
            }
        }

        func acknowledgementMatches(_ operation: NativeTargetOperation,
                                    requestedState: NativeLimitPreferenceState) -> Bool {
            guard let ack = record.acknowledgement else { return false }
            return ack.operation == operation.rawValue &&
                ack.status == NativeTargetAcknowledgementStatus.acknowledged.rawValue &&
                ack.requestedState == requestedState &&
                ack.acknowledgedAt.isFinite && ack.acknowledgedAt > record.createdAt &&
                ack.acknowledgedAt <= record.updatedAt &&
                ack.sequence > record.initialSequence &&
                ack.backendID == record.adapterID &&
                ack.backendRevision == record.adapterRevision &&
                ack.source == record.adapterSource &&
                !ack.executionAuthorized
        }

        switch record.phase {
        case .captured:
            return record.targetState == nil && record.acknowledgement == nil &&
                record.lastReadbackSequence == nil && record.failure == nil
        case .registrationPrepared:
            return record.targetState != nil && record.acknowledgement == nil &&
                record.lastReadbackSequence == nil && record.failure == nil
        case .registrationAcknowledged:
            guard let target = record.targetState else { return false }
            return acknowledgementMatches(.registerTarget, requestedState: target) &&
                record.lastReadbackSequence == nil && record.failure == nil
        case .applied:
            guard let target = record.targetState,
                  let ack = record.acknowledgement else { return false }
            return acknowledgementMatches(.registerTarget, requestedState: target) &&
                record.lastReadbackSequence == ack.sequence && record.failure == nil
        case .restorationPrepared:
            guard let target = record.targetState,
                  let ack = record.acknowledgement else { return false }
            return acknowledgementMatches(.registerTarget, requestedState: target) &&
                record.lastReadbackSequence == ack.sequence && record.failure == nil
        case .restorationAcknowledged:
            guard let ack = record.acknowledgement,
                  let lastSequence = record.lastReadbackSequence else { return false }
            return acknowledgementMatches(.restoreOriginalTarget, requestedState: record.originalState) &&
                lastSequence > record.initialSequence && lastSequence < ack.sequence &&
                record.failure == nil
        case .restored:
            guard let ack = record.acknowledgement else { return false }
            return acknowledgementMatches(.restoreOriginalTarget, requestedState: record.originalState) &&
                record.lastReadbackSequence == ack.sequence && record.failure == nil
        case .reviewRequired:
            return record.failure != nil
        }
    }
}

// Kernel-managed advisory lock for cooperating fixture sessions. This is not
// the production root-owned Helper lock or an authenticated XPC boundary.
private final class NativeTargetSessionOwnershipLock {
    private static let filename = ".native-target-session.lock"
    private let descriptor: Int32

    init(directoryURL: URL) throws {
        guard directoryURL.isFileURL else { throw NativeTargetSessionError.storageFailure }
        let directory = Darwin.open(directoryURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw NativeTargetSessionError.storageFailure }
        defer { Darwin.close(directory) }

        var directoryInfo = stat()
        guard fstat(directory, &directoryInfo) == 0,
              directoryInfo.st_uid == geteuid(),
              (directoryInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              (directoryInfo.st_mode & 0o7777) == 0o700 else {
            throw NativeTargetSessionError.storageFailure
        }

        var fd = openat(directory, Self.filename,
            O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        let created = fd >= 0
        if fd < 0 && errno == EEXIST {
            fd = openat(directory, Self.filename, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { throw NativeTargetSessionError.storageFailure }

        if created && fchmod(fd, mode_t(0o600)) != 0 {
            Darwin.close(fd)
            throw NativeTargetSessionError.storageFailure
        }

        var fileInfo = stat()
        guard fstat(fd, &fileInfo) == 0,
              (fileInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              fileInfo.st_uid == geteuid(),
              (fileInfo.st_mode & 0o7777) == 0o600,
              fileInfo.st_nlink == 1 else {
            Darwin.close(fd)
            throw NativeTargetSessionError.storageFailure
        }

        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let failure = errno
            Darwin.close(fd)
            if failure == EWOULDBLOCK || failure == EAGAIN {
                throw NativeTargetSessionError.ownerBusy
            }
            throw NativeTargetSessionError.storageFailure
        }
        descriptor = fd
    }

    var isHeld: Bool { descriptor >= 0 }

    deinit {
        _ = flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
    }
}

private final class NativeTargetSessionStore {
    private static let filename = "native-target-session.json"
    private let storage: PrivateFileStorage

    init(directoryURL: URL) throws {
        storage = try PrivateFileStorage(directoryURL: directoryURL)
    }

    func load() throws -> NativeTargetSessionRecord? {
        let data = try storage.readFile(Self.filename,
                                        maximumBytes: NativeTargetSessionCodec.maximumBytes)
        return try data.map(NativeTargetSessionCodec.decode)
    }

    func save(_ record: NativeTargetSessionRecord) throws {
        try storage.atomicWrite(NativeTargetSessionCodec.encode(record), name: Self.filename)
    }
}

// Orchestrates only the mock adapter and fixture restoration state machine.
// The persisted owner ID is an audit/continuity marker, not a cross-process lock.
public final class NativeTargetRestorationSession {
    private let lock = NSLock()
    private let ownershipLock: NativeTargetSessionOwnershipLock
    private let store: NativeTargetSessionStore
    private let restoration: NativeRestorationCoordinator
    private let adapter: any NativeTargetAdapter
    private let descriptor: NativeTargetAdapterDescriptor
    private let simulationAllowed: Bool
    private let ownerSessionID = UUID()
    private var record: NativeTargetSessionRecord?
    private var reviewRequired: Bool
    private var lastNow: TimeInterval?
    private var pendingObservation: NativeTargetReadback?
    private var pendingAcknowledgement: NativeTargetAcknowledgement?

    public init(directoryURL: URL, adapter: any NativeTargetAdapter,
                simulationAllowed: Bool = false) throws {
        guard adapter is MockNativeTargetAdapter else {
            throw NativeTargetSessionError.adapterUnavailable
        }
        let descriptor = adapter.descriptor
        guard descriptor.identifier == "mock-poweruiagent-native-target",
              descriptor.revision == "CG-P08-006-mock-v1",
              descriptor.source == .mock,
              descriptor.capabilities == NativeTargetCapability.allCases,
              !descriptor.productionAvailable, !descriptor.executionAuthorized else {
            throw NativeTargetSessionError.adapterUnavailable
        }
        ownershipLock = try NativeTargetSessionOwnershipLock(directoryURL: directoryURL)
        store = try NativeTargetSessionStore(directoryURL: directoryURL)
        restoration = try NativeRestorationCoordinator(directoryURL: directoryURL,
                                                        simulationAllowed: simulationAllowed)
        self.adapter = adapter
        self.descriptor = descriptor
        self.simulationAllowed = simulationAllowed
        let loadedRecord = try store.load()
        record = loadedRecord
        let restorationStatus = restoration.status()
        var requiresReview = restorationStatus.reviewRequired
        if let current = loadedRecord {
            guard let restorationRecord = restorationStatus.record,
                  restorationRecord.snapshot.id == current.snapshotID,
                  restorationRecord.snapshot.host == current.host,
                  restorationRecord.snapshot.originalState == current.originalState else {
                requiresReview = true
                self.reviewRequired = true
                return
            }
            if current.phase != .restored || restorationRecord.phase != .restored ||
                restorationRecord.expectedCurrentState != current.originalState ||
                restorationRecord.desiredState != current.originalState ||
                restorationRecord.appliedState != current.targetState {
                requiresReview = true
            }
        } else if let restorationRecord = restorationStatus.record,
                  restorationRecord.phase != .restored {
            requiresReview = true
        }
        reviewRequired = requiresReview
    }

    public func status() -> NativeTargetSessionStatus {
        lock.lock()
        defer { lock.unlock() }
        return .init(record: record, reviewRequired: reviewRequired,
                     fixtureAdvisoryLockHeld: ownershipLock.isHeld)
    }

    private func check(_ now: TimeInterval) throws {
        guard simulationAllowed else { throw NativeTargetSessionError.simulationRequired }
        guard !reviewRequired else { throw NativeTargetSessionError.reviewRequired }
        guard now.isFinite, now >= 0, lastNow.map({ now > $0 }) ?? true else {
            reviewRequired = true
            throw NativeTargetSessionError.staleObservation
        }
        lastNow = now
        do {
            guard try store.load() == record else {
                reviewRequired = true
                throw NativeTargetSessionError.storageFailure
            }
        } catch {
            reviewRequired = true
            throw NativeTargetSessionError.storageFailure
        }
        if restoration.status().reviewRequired {
            reviewRequired = true
            throw NativeTargetSessionError.reviewRequired
        }
    }

    private func persist(_ next: NativeTargetSessionRecord) throws {
        do {
            try store.save(next)
            record = next
        } catch {
            reviewRequired = true
            throw NativeTargetSessionError.storageFailure
        }
    }

    private func requireRecord(_ phase: NativeTargetSessionPhase) throws -> NativeTargetSessionRecord {
        guard let current = record, current.ownerSessionID == ownerSessionID,
              current.phase == phase else {
            throw NativeTargetSessionError.invalidTransition
        }
        return current
    }

    private func markReview(_ failure: NativeTargetSessionFailure,
                            now: TimeInterval) throws -> Never {
        reviewRequired = true
        pendingObservation = nil
        pendingAcknowledgement = nil
        guard var current = record else { throw NativeTargetSessionError.reviewRequired }
        current.phase = .reviewRequired
        current.failure = failure
        if now.isFinite, now >= current.updatedAt {
            current.updatedAt = now
        }
        do {
            try store.save(current)
            record = current
        } catch {
            throw NativeTargetSessionError.storageFailure
        }
        throw NativeTargetSessionError.reviewRequired
    }

    private func readTarget(host: NativeHostBinding, now: TimeInterval) throws -> NativeTargetReadback {
        let value: NativeTargetReadback
        do {
            value = try adapter.readTarget(host: host, now: now)
        } catch {
            if record != nil { try markReview(.adapterRejected, now: now) }
            throw NativeTargetSessionError.adapterUnavailable
        }
        guard value.host == host, value.backendID == descriptor.identifier,
              value.backendRevision == descriptor.revision, value.source == .mock,
              !value.physicalMachineVerified, !value.executionAuthorized,
              value.sequence >= 0, value.acquiredAt.isFinite, value.acquiredAt >= 0,
              value.acquiredAt <= now,
              now - value.acquiredAt < MockNativeTargetAdapter.observationWindow else {
            try markReview(.adapterIdentityMismatch, now: now)
        }
        return value
    }

    private func acknowledgementIsValid(_ acknowledgement: NativeTargetAcknowledgement,
                                        operation: NativeTargetOperation,
                                        requestedState: NativeLimitPreferenceState,
                                        basedOn observation: NativeTargetReadback,
                                        now: TimeInterval) -> Bool {
        acknowledgement.operation == operation &&
            acknowledgement.status == .acknowledged &&
            acknowledgement.requestedState == requestedState &&
            acknowledgement.acknowledgedAt.isFinite &&
            acknowledgement.acknowledgedAt > observation.acquiredAt &&
            acknowledgement.acknowledgedAt <= now &&
            acknowledgement.sequence > observation.sequence &&
            acknowledgement.backendID == descriptor.identifier &&
            acknowledgement.backendRevision == descriptor.revision &&
            acknowledgement.source == .mock &&
            !acknowledgement.executionAuthorized
    }

    private func expectedRegistration(for state: NativeLimitPreferenceState)
        -> NativeTargetRegistrationState {
        state.featureEnabled == true ? .registered : .notRegistered
    }

    public func capture(host: NativeHostBinding, now: TimeInterval) throws -> NativeStateSnapshot {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        guard record == nil || record?.phase == .restored else {
            throw NativeTargetSessionError.invalidTransition
        }
        let observation = try readTarget(host: host, now: now)
        guard observation.registration != .unknown else {
            throw NativeTargetSessionError.registrationUnknown
        }
        let snapshot: NativeStateSnapshot
        do {
            snapshot = try restoration.capture(host: host,
                originalState: observation.preferenceState, now: now)
        } catch {
            throw NativeTargetSessionError.storageFailure
        }
        let next = NativeTargetSessionRecord(snapshotID: snapshot.id,
            ownerSessionID: ownerSessionID, host: host,
            adapterID: descriptor.identifier, adapterRevision: descriptor.revision,
            adapterSource: descriptor.source.rawValue,
            originalState: observation.preferenceState,
            originalRegistration: observation.registration.rawValue,
            initialSequence: observation.sequence, createdAt: now)
        try persist(next)
        return snapshot
    }

    @discardableResult
    public func prepareRegistration(targetState: NativeLimitPreferenceState,
                                    host: NativeHostBinding, now: TimeInterval) throws
        -> NativeTargetSessionRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        var current = try requireRecord(.captured)
        guard targetState != current.originalState,
              targetState.featureEnabled == true,
              let percent = targetState.targetPercent,
              MockNativeTargetAdapter.supportedTargetRange.contains(percent) else {
            throw NativeTargetSessionError.invalidTarget
        }
        let observation = try readTarget(host: host, now: now)
        guard observation.preferenceState == current.originalState else {
            try markReview(.externalStateChanged, now: now)
        }
        guard observation.registration.rawValue == current.originalRegistration else {
            try markReview(observation.registration == .unknown
                ? .registrationUnknown : .externalStateChanged, now: now)
        }
        do {
            _ = try restoration.prepareApply(snapshotID: current.snapshotID,
                targetState: targetState, observedCurrentState: observation.preferenceState,
                host: host, acquiredAt: observation.acquiredAt, now: now)
        } catch {
            try markReview(.externalStateChanged, now: now)
        }
        current.targetState = targetState
        current.phase = .registrationPrepared
        current.updatedAt = now
        try persist(current)
        pendingObservation = observation
        return current
    }

    @discardableResult
    public func registerPrepared(now: TimeInterval) throws -> NativeTargetAcknowledgement {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        let current = try requireRecord(.registrationPrepared)
        guard let target = current.targetState, let observation = pendingObservation else {
            try markReview(.checkpointMismatch, now: now)
        }
        let acknowledgement: NativeTargetAcknowledgement
        do {
            acknowledgement = try adapter.registerTarget(target,
                expectedCurrentState: current.originalState, basedOn: observation,
                host: current.host, now: now)
        } catch {
            try markReview(.adapterRejected, now: now)
        }
        guard acknowledgementIsValid(acknowledgement, operation: .registerTarget,
            requestedState: target, basedOn: observation, now: now) else {
            try markReview(.acknowledgementMismatch, now: now)
        }
        var next = current
        next.phase = .registrationAcknowledged
        next.acknowledgement = NativeTargetAcknowledgementEvidence(acknowledgement)
        next.updatedAt = now
        try persist(next)
        pendingObservation = nil
        pendingAcknowledgement = acknowledgement
        return acknowledgement
    }

    @discardableResult
    public func confirmRegistration(now: TimeInterval) throws -> NativeTargetSessionRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        var current = try requireRecord(.registrationAcknowledged)
        guard let target = current.targetState,
              let acknowledgement = pendingAcknowledgement else {
            try markReview(.checkpointMismatch, now: now)
        }
        let observation = try readTarget(host: current.host, now: now)
        guard observation.sequence == acknowledgement.sequence else {
            try markReview(.acknowledgementMismatch, now: now)
        }
        guard observation.preferenceState == target else {
            _ = try? restoration.confirmApply(snapshotID: current.snapshotID,
                observedState: observation.preferenceState, host: current.host,
                acquiredAt: observation.acquiredAt, now: now)
            try markReview(.readbackMismatch, now: now)
        }
        guard observation.registration == .registered else {
            try markReview(observation.registration == .unknown
                ? .registrationUnknown : .externalStateChanged, now: now)
        }
        do {
            _ = try restoration.confirmApply(snapshotID: current.snapshotID,
                observedState: observation.preferenceState, host: current.host,
                acquiredAt: observation.acquiredAt, now: now)
        } catch {
            try markReview(.readbackMismatch, now: now)
        }
        current.phase = .applied
        current.lastReadbackSequence = observation.sequence
        current.updatedAt = now
        try persist(current)
        pendingAcknowledgement = nil
        return current
    }

    @discardableResult
    public func observeCurrent(now: TimeInterval) throws -> NativeTargetSessionRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        var current = try requireRecord(.applied)
        guard let target = current.targetState else {
            try markReview(.checkpointMismatch, now: now)
        }
        let observation = try readTarget(host: current.host, now: now)
        guard observation.preferenceState == target else {
            _ = try? restoration.observeCurrent(snapshotID: current.snapshotID,
                observedState: observation.preferenceState, host: current.host,
                acquiredAt: observation.acquiredAt, now: now)
            try markReview(.externalStateChanged, now: now)
        }
        guard observation.registration == .registered else {
            try markReview(observation.registration == .unknown
                ? .registrationUnknown : .externalStateChanged, now: now)
        }
        do {
            _ = try restoration.observeCurrent(snapshotID: current.snapshotID,
                observedState: observation.preferenceState, host: current.host,
                acquiredAt: observation.acquiredAt, now: now)
        } catch {
            try markReview(.externalStateChanged, now: now)
        }
        current.lastReadbackSequence = observation.sequence
        current.updatedAt = now
        try persist(current)
        return current
    }

    @discardableResult
    public func prepareRestore(now: TimeInterval) throws -> NativeTargetSessionRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        var current = try requireRecord(.applied)
        guard let target = current.targetState else {
            try markReview(.checkpointMismatch, now: now)
        }
        let observation = try readTarget(host: current.host, now: now)
        guard observation.preferenceState == target else {
            _ = try? restoration.prepareRestore(snapshotID: current.snapshotID,
                observedCurrentState: observation.preferenceState, host: current.host,
                acquiredAt: observation.acquiredAt, now: now)
            try markReview(.externalStateChanged, now: now)
        }
        guard observation.registration == .registered else {
            try markReview(observation.registration == .unknown
                ? .registrationUnknown : .externalStateChanged, now: now)
        }
        do {
            _ = try restoration.prepareRestore(snapshotID: current.snapshotID,
                observedCurrentState: observation.preferenceState, host: current.host,
                acquiredAt: observation.acquiredAt, now: now)
        } catch {
            try markReview(.externalStateChanged, now: now)
        }
        current.phase = .restorationPrepared
        current.updatedAt = now
        try persist(current)
        pendingObservation = observation
        return current
    }

    @discardableResult
    public func restorePrepared(now: TimeInterval) throws -> NativeTargetAcknowledgement {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        let current = try requireRecord(.restorationPrepared)
        guard let target = current.targetState,
              let observation = pendingObservation else {
            try markReview(.checkpointMismatch, now: now)
        }
        let acknowledgement: NativeTargetAcknowledgement
        do {
            acknowledgement = try adapter.restoreOriginalTarget(current.originalState,
                expectedCurrentState: target,
                basedOn: observation, host: current.host, now: now)
        } catch {
            try markReview(.adapterRejected, now: now)
        }
        guard acknowledgementIsValid(acknowledgement, operation: .restoreOriginalTarget,
            requestedState: current.originalState, basedOn: observation, now: now) else {
            try markReview(.acknowledgementMismatch, now: now)
        }
        var next = current
        next.phase = .restorationAcknowledged
        next.acknowledgement = NativeTargetAcknowledgementEvidence(acknowledgement)
        next.updatedAt = now
        try persist(next)
        pendingObservation = nil
        pendingAcknowledgement = acknowledgement
        return acknowledgement
    }

    @discardableResult
    public func confirmRestore(now: TimeInterval) throws -> NativeTargetSessionRecord {
        lock.lock()
        defer { lock.unlock() }
        try check(now)
        var current = try requireRecord(.restorationAcknowledged)
        guard let acknowledgement = pendingAcknowledgement else {
            try markReview(.checkpointMismatch, now: now)
        }
        let observation = try readTarget(host: current.host, now: now)
        let expectedRegistration = expectedRegistration(for: current.originalState)
        guard observation.sequence == acknowledgement.sequence else {
            try markReview(.acknowledgementMismatch, now: now)
        }
        guard observation.preferenceState == current.originalState else {
            _ = try? restoration.confirmRestore(snapshotID: current.snapshotID,
                observedState: observation.preferenceState, host: current.host,
                acquiredAt: observation.acquiredAt, now: now)
            try markReview(.readbackMismatch, now: now)
        }
        guard observation.registration == expectedRegistration else {
            try markReview(observation.registration == .unknown
                ? .registrationUnknown : .externalStateChanged, now: now)
        }
        do {
            _ = try restoration.confirmRestore(snapshotID: current.snapshotID,
                observedState: observation.preferenceState, host: current.host,
                acquiredAt: observation.acquiredAt, now: now)
        } catch {
            try markReview(.readbackMismatch, now: now)
        }
        current.phase = .restored
        current.lastReadbackSequence = observation.sequence
        current.updatedAt = now
        try persist(current)
        pendingAcknowledgement = nil
        return current
    }
}
#endif

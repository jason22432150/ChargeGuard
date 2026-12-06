#if os(macOS)
import Foundation
import Security
import ChargeGuardIPC

// Internal, offline-only fixture types. A connection is a server-created
// object identity, not a wire credential, PID, UID or OS authentication result.
enum OfflineSessionScope: Equatable, Sendable {
    case statusOnly, simulation, recoveryOnly

    func permits(_ command: OfflineIPCCommand) -> Bool {
        switch (self, command) {
        case (.statusOnly, .syntheticStatus), (.simulation, _),
             (.recoveryOnly, .recoveryLookup(_)): return true
        default: return false
        }
    }
}

final class OfflineFixtureConnection: Sendable {
    fileprivate init() {}
}

struct OfflineSessionGrant: Sendable {
    let sessionID: UUID
    let nonce: String
    let nextSequence: UInt64
    var executionAuthorized: Bool { false }
}

final class OfflineSessionReservation: Sendable {
    let request: OfflineIPCRequest
    fileprivate init(request: OfflineIPCRequest) { self.request = request }
    var executionAuthorized: Bool { false }
}

enum OfflineSessionError: Error, Equatable, Sendable {
    case simulationRequired, unknownConnection, alreadyOpened, noSession
    case capacity, rateLimited, entropyFailure, collision, clockFault
    case expired, wrongSession, wrongNonce, denied, invalidSequence, replay
    case busy, invalidReservation
}

struct OfflineSessionDiagnostics: Equatable, Sendable {
    let connections: Int
    let activeSessions: Int
    let inFlight: Int
    let clockFaultLatched: Bool
    var productionAvailable: Bool { false }
    var executionAuthorized: Bool { false }
}

// All mutable state is serialized by one lock. Explicit time is supplied by
// the fixture harness, not IPC. No transport, timer, service or executor exists.
final class OfflineSessionManager: @unchecked Sendable {
    static let maxConnections = 8
    static let maxSessions = 4
    static let perConnectionLimit = 16
    static let globalLimit = 64
    static let window: TimeInterval = 10
    static let idle: TimeInterval = 60
    static let absolute: TimeInterval = 900
    static let maxIssued = 256
    static let maxRequestIDs = 2048

    private struct Session {
        let id: UUID
        let nonce: String
        let opened: TimeInterval
        var lastAccepted: TimeInterval
        var next: UInt64 = 1
        var accepted = Set<UUID>()
        var pending: OfflineSessionReservation?
        var pendingCommitted = false
    }
    private struct Connection {
        // Retain identity while registered; a closed handle cannot re-register.
        let handle: OfflineFixtureConnection
        let scope: OfflineSessionScope
        var attempts: [TimeInterval] = []
        var opened = false
        var session: Session?
    }

    private let lock = NSLock()
    private let entropy: @Sendable () throws -> Data
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var globalAttempts: [TimeInterval] = []
    private var issuedIDs = Set<UUID>()
    private var issuedNonces = Set<String>()
    private var lastNow: TimeInterval?
    private var clockFault = false

    convenience init(simulationAllowed: Bool = false) throws {
        try self.init(simulationAllowed: simulationAllowed, entropy: {
            var bytes = [UInt8](repeating: 0, count: 48)
            let result = bytes.withUnsafeMutableBytes {
                SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
            }
            guard result == errSecSuccess else { throw OfflineSessionError.entropyFailure }
            return Data(bytes)
        })
    }

    // Internal deterministic entropy injection for fixture tests only.
    init(simulationAllowed: Bool, entropy: @escaping @Sendable () throws -> Data) throws {
        guard simulationAllowed else { throw OfflineSessionError.simulationRequired }
        self.entropy = entropy
    }

    private func checkTime(_ now: TimeInterval) throws {
        guard !clockFault, now.isFinite, now >= 0,
              lastNow.map({ now >= $0 }) ?? true else {
            clockFault = true
            connections.removeAll()
            throw OfflineSessionError.clockFault
        }
        lastNow = now
        // Keep revoked connections registered until explicit close. They
        // cannot handshake again or reset their connection rate budget.
        for key in Array(connections.keys) {
            if let session = connections[key]?.session,
               now - session.opened >= Self.absolute || now - session.lastAccepted >= Self.idle {
                connections[key]?.session = nil
            }
        }
    }

    private func rate(_ key: ObjectIdentifier, now: TimeInterval) throws {
        guard connections[key] != nil else { throw OfflineSessionError.unknownConnection }
        globalAttempts.removeAll { now - $0 >= Self.window }
        guard globalAttempts.count < Self.globalLimit else { throw OfflineSessionError.rateLimited }
        globalAttempts.append(now)
        connections[key]?.attempts.removeAll { now - $0 >= Self.window }
        guard let count = connections[key]?.attempts.count, count < Self.perConnectionLimit
        else { throw OfflineSessionError.rateLimited }
        connections[key]?.attempts.append(now)
    }

    func register(scope: OfflineSessionScope, now: TimeInterval) throws -> OfflineFixtureConnection {
        lock.lock()
        defer { lock.unlock() }
        try checkTime(now)
        guard connections.count < Self.maxConnections else { throw OfflineSessionError.capacity }
        let handle = OfflineFixtureConnection()
        connections[ObjectIdentifier(handle)] = Connection(handle: handle, scope: scope)
        return handle
    }

    func open(_ handle: OfflineFixtureConnection, version: Int = 2,
              now: TimeInterval, requiredScope: OfflineSessionScope? = nil) throws -> OfflineSessionGrant {
        lock.lock()
        defer { lock.unlock() }
        try checkTime(now)
        let key = ObjectIdentifier(handle)
        try rate(key, now: now)
        guard version == OfflineIPCVersion2.version else { throw OfflineIPCError.unsupportedVersion }
        guard var connection = connections[key] else { throw OfflineSessionError.unknownConnection }
        guard requiredScope.map({ $0 == connection.scope }) ?? true else { throw OfflineSessionError.denied }
        guard !connection.opened else { throw OfflineSessionError.alreadyOpened }
        guard connections.values.filter({ $0.session != nil }).count < Self.maxSessions,
              issuedIDs.count < Self.maxIssued else { throw OfflineSessionError.capacity }
        // A failed generation closes this handshake; no retry on the same handle.
        connection.opened = true
        connections[key] = connection
        let random: Data
        do { random = try entropy() } catch { throw OfflineSessionError.entropyFailure }
        guard random.count == 48 else { throw OfflineSessionError.entropyFailure }
        var bytes = Array(random)
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
                            bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11],
                            bytes[12], bytes[13], bytes[14], bytes[15]))
        let nonce = bytes[16..<48].map { String(format: "%02x", Int($0)) }.joined()
        guard !issuedIDs.contains(id), !issuedNonces.contains(nonce) else {
            throw OfflineSessionError.collision
        }
        issuedIDs.insert(id)
        issuedNonces.insert(nonce)
        connection.session = Session(id: id, nonce: nonce, opened: now, lastAccepted: now)
        connections[key] = connection
        return OfflineSessionGrant(sessionID: id, nonce: nonce, nextSequence: 1)
    }

    // Fixed-length comparison without early exit. No compiler-level constant
    // time guarantee is claimed. Codec already validates ASCII length.
    private static func sameNonce(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == 64, y.count == 64 else { return false }
        var difference: UInt8 = 0
        for i in 0..<64 { difference |= x[i] ^ y[i] }
        return difference == 0
    }

    func reserve(_ data: Data, on handle: OfflineFixtureConnection,
                 now: TimeInterval, requiredScope: OfflineSessionScope? = nil) throws -> OfflineSessionReservation {
        lock.lock()
        defer { lock.unlock() }
        try checkTime(now)
        let key = ObjectIdentifier(handle)
        try rate(key, now: now)
        guard var connection = connections[key] else { throw OfflineSessionError.unknownConnection }
        guard requiredScope.map({ $0 == connection.scope }) ?? true else { throw OfflineSessionError.denied }
        // Rate accounting precedes bounded decoding, including malformed requests.
        let request = try OfflineIPCCodec.decodeRequest(data)
        guard var session = connection.session else {
            throw connection.opened ? OfflineSessionError.expired : OfflineSessionError.noSession
        }
        guard request.sessionID == session.id else {
            connections[key]?.session = nil
            throw OfflineSessionError.wrongSession
        }
        guard Self.sameNonce(request.nonce, session.nonce) else {
            connections[key]?.session = nil
            throw OfflineSessionError.wrongNonce
        }
        guard session.pending == nil else { throw OfflineSessionError.busy }
        guard connection.scope.permits(request.command) else { throw OfflineSessionError.denied }
        guard !session.accepted.contains(request.requestID) else { throw OfflineSessionError.replay }
        guard request.sequence == session.next else { throw OfflineSessionError.invalidSequence }
        guard session.accepted.count < Self.maxRequestIDs else { throw OfflineSessionError.capacity }
        let reservation = OfflineSessionReservation(request: request)
        session.pending = reservation
        session.pendingCommitted = false
        connection.session = session
        connections[key] = connection
        return reservation
    }

    // This is only volatile fixture completion, not a durable admission receipt.
    // A future coordinator must commit its journal before real/mock dispatch.
    // The exact reservation identity prevents stale callbacks advancing a session.
    func finish(_ reservation: OfflineSessionReservation, on handle: OfflineFixtureConnection,
                admitted: Bool, now: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        try checkTime(now)
        let key = ObjectIdentifier(handle)
        guard var connection = connections[key], var session = connection.session,
              let pending = session.pending, pending === reservation else {
            throw OfflineSessionError.invalidReservation
        }
        if session.pendingCommitted {
            guard admitted else { throw OfflineSessionError.invalidReservation }
            session.pending = nil
            session.pendingCommitted = false
            if session.next == 0 {
                connection.session = nil
                connections[key] = connection
                return
            }
            connection.session = session
            connections[key] = connection
            return
        }
        session.pending = nil
        if admitted {
            session.accepted.insert(reservation.request.requestID)
            session.lastAccepted = now
            if let next = Self.nextSequence(after: session.next) {
                session.next = next
            } else {
                connection.session = nil
                connections[key] = connection
                return
            }
        }
        connection.session = session
        connections[key] = connection
    }

    // Volatile fixture admission before mock handoff, retaining in-flight
    // reservation until finish. Never substitute for a durable transaction.
    func commitPending(_ reservation: OfflineSessionReservation, on handle: OfflineFixtureConnection,
                       now: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        try checkTime(now)
        let key = ObjectIdentifier(handle)
        guard var connection = connections[key], var session = connection.session,
              let pending = session.pending, pending === reservation,
              !session.pendingCommitted else { throw OfflineSessionError.invalidReservation }
        session.accepted.insert(reservation.request.requestID)
        session.lastAccepted = now
        // Zero is an internal exhausted sentinel, never an accepted sequence.
        session.next = Self.nextSequence(after: session.next) ?? 0
        session.pendingCommitted = true
        connection.session = session
        connections[key] = connection
    }

    func validateCommitted(_ reservation: OfflineSessionReservation, on handle: OfflineFixtureConnection,
                           now: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        try checkTime(now)
        guard let session = connections[ObjectIdentifier(handle)]?.session,
              let pending = session.pending, pending === reservation,
              session.pendingCommitted else { throw OfflineSessionError.invalidReservation }
    }

    func observeTime(_ now: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        try checkTime(now)
    }

    static func nextSequence(after current: UInt64) -> UInt64? {
        guard current > 0, current < UInt64.max else { return nil }
        return current + 1
    }

    // For interruption, logout, sleep/wake, update or policy change. No
    // re-handshake on revoked handles. Close releases the bounded slot.
    func revokeAll() {
        lock.lock()
        defer { lock.unlock() }
        for key in Array(connections.keys) {
            connections[key]?.opened = true
            connections[key]?.session = nil
        }
    }

    func close(_ handle: OfflineFixtureConnection) {
        lock.lock()
        defer { lock.unlock() }
        connections.removeValue(forKey: ObjectIdentifier(handle))
    }

    func diagnostics() -> OfflineSessionDiagnostics {
        lock.lock()
        defer { lock.unlock() }
        let active = connections.values.compactMap { $0.session }
        return OfflineSessionDiagnostics(connections: connections.count,
            activeSessions: active.count, inFlight: active.filter { $0.pending != nil }.count,
            clockFaultLatched: clockFault)
    }
}
#endif

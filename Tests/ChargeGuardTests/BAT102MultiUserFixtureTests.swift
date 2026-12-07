import Foundation
import XCTest
import ChargeGuardIPC
@testable import ChargeGuardHelperCore

#if os(macOS)
// CG-P08-013-R01: deterministic, test-target-only BAT-102 event harness.
// This is a synthetic policy model layered on the existing offline coordinator,
// not an OS identity provider, transport adapter or production authorization.
// Event and mutation calls are serialized by the test driver or a shared
// test-only gate in the concurrent cases. Durable reopen remains separate. No hardware, service or OS session access.
private struct BAT102Peer: Hashable {
    let uid: UInt32
    let pid: UInt32
    let auditSession: UInt32
}

private struct BAT102Console: Equatable {
    let uid: UInt32?
    let generation: UInt64
    let fresh: Bool
}

private struct BAT102Host: Equatable {
    let id: UUID
    let generation: UInt64
}

private enum BAT102FixtureError: Error, Equatable {
    case denied, staleSession, reviewRequired, incompatibleVersion
}

// Independent test-only target evidence; not native observation or execution.
private final class BAT102IndependentTargetOracle {
    struct Snapshot: Equatable { let generation: Int; let value: Int }
    private(set) var sample = Snapshot(generation: 1, value: 60)
    private(set) var reads = 0
    func read() -> Snapshot { reads += 1; return sample }
    func externalUpdate(value: Int) {
        sample = Snapshot(generation: sample.generation + 1, value: value)
    }
}

private final class BAT102Fixture {
    struct Session {
        let fixturePeerIdentity: BAT102Peer
        let console: BAT102Console
        let authorizationEpoch: UInt64
        let powerGeneration: UInt64
        let host: BAT102Host
        let serviceGeneration: UInt64
        let protocolVersion: UInt16
        let connection: OfflineFixtureConnection
        let grant: OfflineSessionGrant
    }

    let simulated = true
    let productionPeerAuthenticated = false
    let hardwareExecutionAuthorized = false
    private let coordinator: OfflineSingleWriterCoordinator
    private let allowlistedPeers: Set<BAT102Peer>
    private var authorizedUIDs: Set<UInt32>
    private var console: BAT102Console
    private var epoch: UInt64 = 0
    private var sleeping = false
    private var powerGeneration: UInt64 = 0
    private var host: BAT102Host
    private var serviceGeneration: UInt64 = 1
    private var serviceVersion: UInt16 = 2
    private var hostTrusted = true
    // Test-driver-supplied origin; NOT stored in the actual checkpoint.
    private let journalHostMatches: Bool
    private let targetOracle: BAT102IndependentTargetOracle?
    private let targetBaseline: BAT102IndependentTargetOracle.Snapshot?
    private var externalConflict = false
    private var targetKnown = true
    private var sessions: [UUID: Session] = [:]
    private var pending: (token: OfflineWriterToken, session: Session)?
    private var preferences: [UInt32: String] = [:]
    private(set) var targetRevision = 0
    private(set) var now: TimeInterval = 0

    init(console: BAT102Console, allowlistedPeers: Set<BAT102Peer>,
         authorizedUIDs: Set<UInt32> = [],
         host: BAT102Host = BAT102Host(id: UUID(), generation: 1),
         serviceGeneration: UInt64 = 1,
         journalOrigin: BAT102Host? = nil,
         targetOracle: BAT102IndependentTargetOracle? = nil,
         durableCoordinator: OfflineSingleWriterCoordinator? = nil) throws {
        journalHostMatches = durableCoordinator == nil || journalOrigin == host
        self.targetOracle = targetOracle
        targetBaseline = targetOracle?.read()
        self.serviceGeneration = serviceGeneration
        self.host = host
        self.console = console
        self.allowlistedPeers = allowlistedPeers
        self.authorizedUIDs = authorizedUIDs
        if let durableCoordinator {
            coordinator = durableCoordinator
            // No independent current target observation on reopen. Journal history
            // is not proof of the current native target or revision.
            targetKnown = false
        } else {
            coordinator = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        }
    }

    func tick() { now += 1 }

    func setConsole(_ observation: BAT102Console) {
        guard observation != console else { return }
        console = observation
        revokeAll()
    }

    func setAuthorizedUIDs(_ uids: Set<UInt32>) {
        guard uids != authorizedUIDs else { return }
        authorizedUIDs = uids
        advanceAuthorizationEpoch()
    }

    // Policy evidence may change even when the allowed UID set is unchanged.
    func advanceAuthorizationEpoch() {
        epoch += 1
        revokeAll()
    }

    private func revokeAll() {
        coordinator.revokeAll()
        for session in sessions.values { coordinator.close(session.connection) }
        sessions.removeAll()
        if coordinator.diagnostics().phase == .abortedBeforeDispatch { pending = nil }
    }

    // Explicit synthetic power events; wake never restores cached evidence.
    func sleep() {
        sleeping = true
        powerGeneration += 1
        revokeAll()
    }

    func wake() {
        powerGeneration += 1
        revokeAll()
        sleeping = false
        console = BAT102Console(uid: nil, generation: console.generation + 1, fresh: false)
    }

    // A trusted fixture event can identify an exact audit session. Closing
    // a connection never revokes unrelated connections or restores a target.
    func logout(_ peer: BAT102Peer) {
        let matching = sessions.values.filter {
            $0.fixturePeerIdentity.uid == peer.uid &&
                $0.fixturePeerIdentity.auditSession == peer.auditSession
        }
        for session in matching { disconnect(session) }
    }

    func disconnect(_ session: Session) {
        guard let current = sessions[session.grant.sessionID],
              current.connection === session.connection else { return }
        coordinator.close(session.connection)
        sessions.removeValue(forKey: session.grant.sessionID)
        if coordinator.diagnostics().phase == .abortedBeforeDispatch { pending = nil }
    }

    // Synthetic generation changes only: no actual process restart or store reopen.
    func restartService() {
        serviceGeneration += 1
        revokeAll()
        console = BAT102Console(uid: nil, generation: console.generation + 1, fresh: false)
    }

    func changeServiceVersion(_ version: UInt16) {
        guard version != serviceVersion else { return }
        serviceVersion = version
        serviceGeneration += 1
        revokeAll()
    }

    // Untrusted/mismatched host evidence is a fault, not permission to adopt
    // another host's identity. No reset API within this fixture lifetime.
    func observeHost(_ observation: BAT102Host) {
        guard observation != host else { return }
        hostTrusted = false
        revokeAll()
    }

    // Synthetic independent observation conflicts with the fixture baseline.
    // Do not adopt or overwrite it, retry, restore, or publish a cached target.
    func observeExternalTargetConflict() {
        externalConflict = true
        targetKnown = false
        revokeAll()
    }

    private func detectExternalConflict() {
        guard !externalConflict, let targetOracle, let targetBaseline else { return }
        if targetOracle.read() != targetBaseline { observeExternalTargetConflict() }
    }

    private func allowed(_ peer: BAT102Peer) -> Bool {
        hostTrusted && journalHostMatches && !sleeping && console.fresh && console.uid == peer.uid &&
            allowlistedPeers.contains(peer) && authorizedUIDs.contains(peer.uid)
    }

    func open(_ peer: BAT102Peer, protocolVersion: UInt16 = 2) throws -> Session {
        detectExternalConflict()
        guard allowed(peer) else { throw BAT102FixtureError.denied }
        guard protocolVersion == 2, serviceVersion == 2 else {
            throw BAT102FixtureError.incompatibleVersion
        }
        guard !externalConflict, coordinator.diagnostics().phase != .reviewRequired else {
            throw BAT102FixtureError.reviewRequired
        }
        let connection = try coordinator.register(scope: .simulation, now: now)
        do {
            let grant = try coordinator.open(connection, now: now)
            let session = Session(fixturePeerIdentity: peer, console: console,
                authorizationEpoch: epoch, powerGeneration: powerGeneration,
                host: host, serviceGeneration: serviceGeneration,
                protocolVersion: protocolVersion, connection: connection, grant: grant)
            sessions[grant.sessionID] = session
            return session
        } catch {
            coordinator.close(connection)
            throw error
        }
    }

    private func validate(_ session: Session, peer: BAT102Peer) throws {
        guard !externalConflict, allowed(peer), session.fixturePeerIdentity == peer,
              session.console == console, session.authorizationEpoch == epoch,
              session.powerGeneration == powerGeneration,
              session.host == host, session.serviceGeneration == serviceGeneration,
              session.protocolVersion == 2, serviceVersion == 2,
              let current = sessions[session.grant.sessionID],
              current.connection === session.connection,
              current.grant.nonce == session.grant.nonce,
              current.grant.nextSequence == session.grant.nextSequence
        else { throw BAT102FixtureError.staleSession }
    }

    // Trusted test driver packet builder; not a caller-facing secret getter.
    func request(_ session: Session, sequence: UInt64 = 1, id: UUID = UUID(),
                 nonce: String? = nil) throws -> Data {
        try OfflineIPCCodec.encodeRequest(OfflineIPCRequest(requestID: id,
            sessionID: session.grant.sessionID, nonce: nonce ?? session.grant.nonce,
            sequence: sequence, command: .mockOperation(.hysteresis)))
    }

    func prepare(_ data: Data, session: Session, peer: BAT102Peer) throws -> OfflineWriterToken {
        detectExternalConflict()
        try validate(session, peer: peer)
        do {
            let token = try coordinator.prepare(data, on: session.connection, now: now)
            pending = (token, session)
            return token
        } catch let error as OfflineSessionError {
            // The actual session manager invalidates wrong session/nonce.
            // Do not leave a synthetic preference capability usable afterward.
            switch error {
            case .wrongSession, .wrongNonce, .expired, .unknownConnection, .noSession:
                disconnect(session)
            default: break
            }
            throw error
        }
    }

    func dispatch(_ token: OfflineWriterToken, peer: BAT102Peer) throws {
        detectExternalConflict()
        guard let pending, pending.token === token else { throw BAT102FixtureError.staleSession }
        try validate(pending.session, peer: peer)
        try coordinator.dispatch(token, now: now)
    }

    // Synthetic executor evidence only. A late ACK cannot clear the review gate.
    func acknowledge(_ token: OfflineWriterToken) throws {
        detectExternalConflict()
        try coordinator.acknowledge(token, succeeded: true, now: now)
    }

    func confirm(_ token: OfflineWriterToken, matches: Bool) throws -> OfflineIPCReply? {
        detectExternalConflict()
        let reply = try coordinator.confirm(token, matches: matches, now: now)
        if reply != nil {
            targetRevision += 1
            targetKnown = true
            pending = nil
        }
        return reply
    }

    func target(for _: BAT102Peer) -> Int? {
        detectExternalConflict()
        return targetKnown ? targetRevision : nil
    }
    // Model a caller-scoped private data boundary using a synthetic active
    // capability; the actual UI may eventually use a separate read-only scope.
    // The test driver still sees Session.grant; no OS secret isolation claimed.
    func preference(for uid: UInt32, session: Session, peer: BAT102Peer) throws -> String? {
        try validate(session, peer: peer)
        guard uid == peer.uid else { throw BAT102FixtureError.denied }
        return preferences[uid]
    }

    func setPreference(_ value: String, for uid: UInt32, session: Session,
                       peer: BAT102Peer) throws {
        try validate(session, peer: peer)
        guard uid == peer.uid else { throw BAT102FixtureError.denied }
        preferences[uid] = value
    }
    func diagnostics() -> OfflineWriterDiagnostics { coordinator.diagnostics() }
}

final class BAT102MultiUserFixtureTests: XCTestCase {
    private let a = BAT102Peer(uid: 501, pid: 1001, auditSession: 10)
    private let b = BAT102Peer(uid: 502, pid: 1002, auditSession: 20)

    private func fixture(authorized: Set<UInt32> = [501, 502]) throws -> BAT102Fixture {
        try BAT102Fixture(console: BAT102Console(uid: a.uid, generation: 1, fresh: true),
                          allowlistedPeers: [a, b], authorizedUIDs: authorized)
    }

    private func switchToB(_ f: BAT102Fixture) {
        f.tick()
        f.setConsole(BAT102Console(uid: b.uid, generation: 2, fresh: true))
    }

    private func expectDenied(_ error: BAT102FixtureError, _ action: () throws -> Void,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) {
            XCTAssertEqual($0 as? BAT102FixtureError, error, file: file, line: line)
        }
    }

    private func assertSafety(_ f: BAT102Fixture, dispatches: Int,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(f.simulated, file: file, line: line)
        XCTAssertFalse(f.productionPeerAuthenticated, file: file, line: line)
        XCTAssertFalse(f.hardwareExecutionAuthorized, file: file, line: line)
        XCTAssertFalse(f.diagnostics().executionAuthorized, file: file, line: line)
        XCTAssertFalse(f.diagnostics().productionAvailable, file: file, line: line)
        XCTAssertEqual(f.diagnostics().mockDispatchCount, dispatches, file: file, line: line)
    }

    // BAT102-AC-001/002: synthetic shared revision and per-user preference.
    func testSharedVerifiedRevisionAndIsolatedPreferences() throws {
        let f = try fixture()
        let s = try f.open(a)
        try f.setPreference("zh-Hant", for: a.uid, session: s, peer: a)
        let token = try f.prepare(f.request(s), session: s, peer: a)
        try f.dispatch(token, peer: a)
        try f.acknowledge(token)
        XCTAssertEqual(f.target(for: a), 0)
        XCTAssertEqual(f.target(for: b), 0)
        let reply = try XCTUnwrap(f.confirm(token, matches: true))
        XCTAssertEqual(reply.result, .mockCompleted)
        switchToB(f)
        XCTAssertEqual(f.target(for: a), 1)
        XCTAssertEqual(f.target(for: b), 1)
        let second = try f.open(b)
        try f.setPreference("en", for: b.uid, session: second, peer: b)
        XCTAssertEqual(try f.preference(for: b.uid, session: second, peer: b), "en")
        f.setConsole(BAT102Console(uid: a.uid, generation: 3, fresh: true))
        let fresh = try f.open(a)
        XCTAssertEqual(try f.preference(for: a.uid, session: fresh, peer: a), "zh-Hant")
        XCTAssertEqual(f.diagnostics().phase, .verified)
        XCTAssertFalse(f.diagnostics().writerHeld)
        assertSafety(f, dispatches: 1)
    }

    // BAT102-AC-003/004/005/006/007: explicit synthetic admission.
    func testDefaultDenyWrongConsoleUnknownStaleAndUnlistedPeer() throws {
        let denied = try fixture(authorized: [])
        expectDenied(.denied) { _ = try denied.open(a) }
        assertSafety(denied, dispatches: 0)
        let f = try fixture()
        expectDenied(.denied) { _ = try f.open(b) }
        let unlisted = BAT102Peer(uid: a.uid, pid: 999, auditSession: a.auditSession)
        expectDenied(.denied) { _ = try f.open(unlisted) }
        f.setConsole(BAT102Console(uid: nil, generation: 2, fresh: true))
        expectDenied(.denied) { _ = try f.open(a) }
        f.setConsole(BAT102Console(uid: a.uid, generation: 3, fresh: false))
        expectDenied(.denied) { _ = try f.open(a) }
        XCTAssertEqual(f.diagnostics().admittedCount, 0)
        assertSafety(f, dispatches: 0)
    }

    // BAT102-AC-008 (partial): UID/PID/audit session and console generation.
    func testPeerBindingAndGenerationCannotBeReused() throws {
        let f = try fixture()
        let s = try f.open(a)
        let bytes = try f.request(s)
        for peer in [
            b,
            BAT102Peer(uid: a.uid, pid: 999, auditSession: a.auditSession),
            BAT102Peer(uid: a.uid, pid: a.pid, auditSession: 99)
        ] {
            expectDenied(.staleSession) { _ = try f.prepare(bytes, session: s, peer: peer) }
        }
        f.setConsole(BAT102Console(uid: a.uid, generation: 2, fresh: true))
        expectDenied(.staleSession) { _ = try f.prepare(bytes, session: s, peer: a) }
        let newSession = try f.open(a)
        XCTAssertNotEqual(s.grant.sessionID, newSession.grant.sessionID)
        XCTAssertNotEqual(s.grant.nonce, newSession.grant.nonce)
        XCTAssertEqual(f.diagnostics().admittedCount, 0)
        assertSafety(f, dispatches: 0)
    }

    // R09: isolate each synthetic Session field while the real capability
    // remains active. This is not OS peer authentication.
    func testIndependentSessionBindingsPreserveVerifiedTarget() throws {
        let f = try fixture()
        let initial = try f.open(a)
        let first = try f.prepare(f.request(initial), session: initial, peer: a)
        try f.dispatch(first, peer: a)
        try f.acknowledge(first)
        XCTAssertNotNil(try f.confirm(first, matches: true))
        let s = try f.open(a)
        let bytes = try f.request(s)
        for field in ["uid", "pid", "audit", "consoleUID", "consoleGeneration",
                      "consoleFresh", "epoch", "power", "hostID", "hostGeneration",
                      "serviceGeneration", "protocol"] {
            let altered = BAT102Fixture.Session(
                fixturePeerIdentity: BAT102Peer(
                    uid: field == "uid" ? b.uid : a.uid,
                    pid: field == "pid" ? a.pid + 1 : a.pid,
                    auditSession: field == "audit" ? a.auditSession + 1 : a.auditSession),
                console: BAT102Console(
                    uid: field == "consoleUID" ? b.uid : s.console.uid,
                    generation: s.console.generation + (field == "consoleGeneration" ? 1 : 0),
                    fresh: field == "consoleFresh" ? !s.console.fresh : s.console.fresh),
                authorizationEpoch: s.authorizationEpoch + (field == "epoch" ? 1 : 0),
                powerGeneration: s.powerGeneration + (field == "power" ? 1 : 0),
                host: BAT102Host(id: field == "hostID" ? UUID() : s.host.id,
                                 generation: s.host.generation + (field == "hostGeneration" ? 1 : 0)),
                serviceGeneration: s.serviceGeneration + (field == "serviceGeneration" ? 1 : 0),
                protocolVersion: s.protocolVersion + (field == "protocol" ? 1 : 0),
                connection: s.connection, grant: s.grant)
            XCTAssertThrowsError(try f.prepare(bytes, session: altered, peer: a), field) {
                XCTAssertEqual($0 as? BAT102FixtureError, .staleSession, field)
            }
            XCTAssertEqual(f.target(for: a), 1, field)
            XCTAssertEqual(f.target(for: b), 1, field)
            XCTAssertEqual(f.diagnostics().admittedCount, 1, field)
            XCTAssertEqual(f.diagnostics().phase, .verified, field)
            XCTAssertFalse(f.diagnostics().writerHeld, field)
            assertSafety(f, dispatches: 1)
        }
        // Positive control: identical packet and original session still work.
        let valid = try f.prepare(bytes, session: s, peer: a)
        let second = try f.open(a)
        XCTAssertThrowsError(try f.prepare(f.request(second), session: second, peer: a)) {
            XCTAssertEqual($0 as? OfflineWriterError, .busy)
        }
        XCTAssertEqual(f.target(for: a), 1)
        XCTAssertEqual(f.target(for: b), 1)
        XCTAssertEqual(f.diagnostics().admittedCount, 2)
        XCTAssertTrue(f.diagnostics().writerHeld)
        assertSafety(f, dispatches: 1)
        try f.dispatch(valid, peer: a)
        try f.acknowledge(valid)
        XCTAssertNotNil(try f.confirm(valid, matches: true))
        XCTAssertEqual(f.target(for: a), 2)
        XCTAssertEqual(f.target(for: b), 2)
        XCTAssertFalse(f.diagnostics().writerHeld)
        assertSafety(f, dispatches: 2)
    }

    // R11: independently vary connection and grant fields in the synthetic
    // capability. The grant is an immutable handshake snapshot, not a live counter.
    func testConnectionAndGrantBindingProtectsMutationAndPreferences() throws {
        let f = try fixture()
        let first = try f.open(a)
        let initial = try f.prepare(f.request(first), session: first, peer: a)
        try f.dispatch(initial, peer: a)
        try f.acknowledge(initial)
        XCTAssertNotNil(try f.confirm(initial, matches: true))
        let s = try f.open(a)
        let other = try f.open(a)
        try f.setPreference("zh-Hant", for: a.uid, session: s, peer: a)
        let bytes = try f.request(s)
        for field in ["connection", "sessionID", "nonce", "nextSequence", "wholeGrant"] {
            let altered = BAT102Fixture.Session(
                fixturePeerIdentity: s.fixturePeerIdentity, console: s.console,
                authorizationEpoch: s.authorizationEpoch, powerGeneration: s.powerGeneration,
                host: s.host, serviceGeneration: s.serviceGeneration,
                protocolVersion: s.protocolVersion,
                connection: field == "connection" ? other.connection : s.connection,
                grant: field == "wholeGrant" ? other.grant : OfflineSessionGrant(
                    sessionID: field == "sessionID" ? other.grant.sessionID : s.grant.sessionID,
                    nonce: field == "nonce" ? other.grant.nonce : s.grant.nonce,
                    nextSequence: s.grant.nextSequence + (field == "nextSequence" ? 1 : 0)))
            expectDenied(.staleSession) { _ = try f.prepare(bytes, session: altered, peer: a) }
            expectDenied(.staleSession) { _ = try f.preference(for: a.uid, session: altered, peer: a) }
            expectDenied(.staleSession) {
                try f.setPreference("unexpected", for: a.uid, session: altered, peer: a)
            }
            XCTAssertEqual(try f.preference(for: a.uid, session: s, peer: a), "zh-Hant", field)
            XCTAssertEqual(f.target(for: a), 1, field)
            XCTAssertEqual(f.target(for: b), 1, field)
            XCTAssertEqual(f.diagnostics().admittedCount, 1, field)
            XCTAssertEqual(f.diagnostics().phase, .verified, field)
            XCTAssertFalse(f.diagnostics().writerHeld, field)
            assertSafety(f, dispatches: 1)
        }
        // Both original capabilities remain usable; rejected wrapper attempts
        // neither consume a packet nor revoke the unrelated connection.
        let token = try f.prepare(bytes, session: s, peer: a)
        try f.dispatch(token, peer: a)
        try f.acknowledge(token)
        XCTAssertNotNil(try f.confirm(token, matches: true))
        let next = try f.prepare(f.request(other), session: other, peer: a)
        try f.dispatch(next, peer: a)
        try f.acknowledge(next)
        XCTAssertNotNil(try f.confirm(next, matches: true))
        XCTAssertEqual(f.target(for: a), 3)
        XCTAssertEqual(f.target(for: b), 3)
        XCTAssertEqual(f.diagnostics().admittedCount, 3)
        XCTAssertFalse(f.diagnostics().writerHeld)
        assertSafety(f, dispatches: 3)
    }

    // BAT102-AC-009/010/011/012: FUS, background denial and actual codec/session checks.
    func testSwitchRequiresFreshExplicitlyAuthorizedHandshake() throws {
        let f = try fixture(authorized: [a.uid])
        let old = try f.open(a)
        let oldRequest = try f.request(old)
        switchToB(f)
        expectDenied(.staleSession) { _ = try f.prepare(oldRequest, session: old, peer: a) }
        expectDenied(.denied) { _ = try f.open(b) }
        f.setAuthorizedUIDs([a.uid, b.uid])
        let fresh = try f.open(b)
        XCTAssertNotEqual(old.grant.sessionID, fresh.grant.sessionID)
        XCTAssertNotEqual(old.grant.nonce, fresh.grant.nonce)
        XCTAssertThrowsError(try f.prepare(oldRequest, session: fresh, peer: b)) {
            XCTAssertEqual($0 as? OfflineSessionError, .wrongSession)
        }
        XCTAssertEqual(f.diagnostics().admittedCount, 0)
        assertSafety(f, dispatches: 0)
    }

    // BAT102-AC-014: busy from the real coordinator, no delayed dispatch.
    // Two connections from the same synthetic peer, not a cross-UID race (AC-013).
    func testBusySecondConnectionNeverQueues() throws {
        let f = try fixture()
        let first = try f.open(a)
        let second = try f.open(a)
        let token = try f.prepare(f.request(first), session: first, peer: a)
        XCTAssertThrowsError(try f.prepare(f.request(second), session: second, peer: a)) {
            XCTAssertEqual($0 as? OfflineWriterError, .busy)
        }
        XCTAssertEqual(f.diagnostics().admittedCount, 1)
        try f.dispatch(token, peer: a)
        try f.acknowledge(token)
        XCTAssertNotNil(try f.confirm(token, matches: true))
        f.tick()
        XCTAssertFalse(f.diagnostics().writerHeld)
        XCTAssertEqual(f.targetRevision, 1)
        assertSafety(f, dispatches: 1)
    }

    // BAT102-AC-015: switch after prepare but before mock dispatch.
    func testSwitchBeforeDispatchAbortsAndFreshUserCanPrepare() throws {
        let f = try fixture()
        let s = try f.open(a)
        let id = UUID()
        let token = try f.prepare(f.request(s, id: id), session: s, peer: a)
        switchToB(f)
        XCTAssertEqual(f.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertFalse(f.diagnostics().writerHeld)
        expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
        let newSession = try f.open(b)
        XCTAssertThrowsError(try f.prepare(f.request(newSession, id: id), session: newSession, peer: b)) {
            XCTAssertEqual($0 as? OfflineWriterError, .replay)
        }
        _ = try f.prepare(f.request(newSession), session: newSession, peer: b)
        XCTAssertEqual(f.targetRevision, 0)
        assertSafety(f, dispatches: 0)
    }

    // BAT102-AC-016/034: after dispatch, review blocks handover and late evidence.
    func testSwitchAfterDispatchRetainsReviewAndLateEvidence() throws {
        let f = try fixture()
        let s = try f.open(a)
        let token = try f.prepare(f.request(s), session: s, peer: a)
        try f.dispatch(token, peer: a)
        switchToB(f)
        XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(f.diagnostics().writerHeld)
        expectDenied(.reviewRequired) { _ = try f.open(b) }
        expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
        try f.acknowledge(token)
        XCTAssertNil(try f.confirm(token, matches: true))
        XCTAssertTrue(f.diagnostics().acknowledgementObserved)
        XCTAssertTrue(f.diagnostics().readbackObserved)
        XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
        XCTAssertEqual(f.targetRevision, 0)
        assertSafety(f, dispatches: 1)
    }

    // BAT102-AC-018/029: console disappears or synthetic policy epoch changes.
    func testConsoleLossAndAuthorizationChangeRevokeExistingSession() throws {
        for loseConsole in [true, false] {
            let f = try fixture()
            let s = try f.open(a)
            let token = try f.prepare(f.request(s), session: s, peer: a)
            if loseConsole {
                f.setConsole(BAT102Console(uid: nil, generation: 2, fresh: false))
            } else {
                f.setAuthorizedUIDs([b.uid])
            }
            XCTAssertEqual(f.diagnostics().phase, .abortedBeforeDispatch)
            expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
            expectDenied(.denied) { _ = try f.open(a) }
            XCTAssertEqual(f.targetRevision, 0)
            assertSafety(f, dispatches: 0)
        }
    }

    // BAT102-AC-027: mismatch cannot publish a verified target revision.
    func testReadbackMismatchDoesNotPublishTarget() throws {
        let f = try fixture()
        let s = try f.open(a)
        let token = try f.prepare(f.request(s), session: s, peer: a)
        try f.dispatch(token, peer: a)
        try f.acknowledge(token)
        XCTAssertNil(try f.confirm(token, matches: false))
        XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
        XCTAssertEqual(f.targetRevision, 0)
        expectDenied(.reviewRequired) { _ = try f.open(a) }
        assertSafety(f, dispatches: 1)
    }
    // BAT102-AC-019/021: no dispatch during sleep, no cached console on wake.
    func testSleepBeforeDispatchAndWakeRequiresFreshEvidence() throws {
        let f = try fixture()
        let old = try f.open(a)
        let id = UUID()
        let bytes = try f.request(old, id: id)
        let token = try f.prepare(bytes, session: old, peer: a)
        f.tick()
        f.sleep()
        XCTAssertEqual(f.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertFalse(f.diagnostics().writerHeld)
        expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
        expectDenied(.denied) { _ = try f.open(a) }
        f.tick()
        f.wake()
        expectDenied(.denied) { _ = try f.open(a) }
        f.setConsole(BAT102Console(uid: a.uid, generation: 3, fresh: true))
        expectDenied(.staleSession) { _ = try f.prepare(bytes, session: old, peer: a) }
        let fresh = try f.open(a)
        XCTAssertNotEqual(old.grant.sessionID, fresh.grant.sessionID)
        XCTAssertNotEqual(old.grant.nonce, fresh.grant.nonce)
        XCTAssertThrowsError(try f.prepare(f.request(fresh, id: id), session: fresh, peer: a)) {
            XCTAssertEqual($0 as? OfflineWriterError, .replay)
        }
        XCTAssertEqual(f.targetRevision, 0)
        XCTAssertEqual(f.diagnostics().admittedCount, 1)
        assertSafety(f, dispatches: 0)
    }

    // BAT102-AC-020: both dispatched and acknowledged phases must stay locked.
    func testSleepAfterDispatchOrAckKeepsReviewAcrossWake() throws {
        for acknowledged in [false, true] {
            let f = try fixture()
            let old = try f.open(a)
            let token = try f.prepare(f.request(old), session: old, peer: a)
            try f.dispatch(token, peer: a)
            if acknowledged { try f.acknowledge(token) }
            f.tick()
            f.sleep()
            XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
            XCTAssertTrue(f.diagnostics().writerHeld)
            f.wake()
            f.setConsole(BAT102Console(uid: b.uid, generation: 3, fresh: true))
            expectDenied(.reviewRequired) { _ = try f.open(b) }
            if !acknowledged { try f.acknowledge(token) }
            XCTAssertNil(try f.confirm(token, matches: true))
            XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
            XCTAssertEqual(f.targetRevision, 0)
            XCTAssertEqual(f.diagnostics().admittedCount, 1)
            assertSafety(f, dispatches: 1)
        }
    }

    // BAT102-AC-017 partial: precise synthetic audit-session logout.
    // This does not create an actual FUS background login or OS audit event.
    func testExactAuditSessionLogoutDoesNotRevokeUnrelatedSession() throws {
        let other = BAT102Peer(uid: a.uid, pid: 1003, auditSession: 30)
        let f = try BAT102Fixture(console: BAT102Console(uid: a.uid, generation: 1, fresh: true),
                                  allowlistedPeers: [a, other], authorizedUIDs: [a.uid])
        let old = try f.open(a)
        let surviving = try f.open(other)
        let token = try f.prepare(f.request(surviving), session: surviving, peer: other)
        f.logout(a)
        expectDenied(.staleSession) { _ = try f.prepare(f.request(old), session: old, peer: a) }
        XCTAssertEqual(f.diagnostics().phase, .prepared)
        try f.dispatch(token, peer: other)
        try f.acknowledge(token)
        XCTAssertNotNil(try f.confirm(token, matches: true))
        XCTAssertEqual(f.targetRevision, 1)
        assertSafety(f, dispatches: 1)
    }

    // R12: a foreign UID logout sharing the active audit number must not
    // revoke the console writer. Synthetic event only, not an OS background login.
    func testForeignUIDLogoutPreservesConsoleWriterAndPreferences() throws {
        let background = BAT102Peer(uid: b.uid, pid: b.pid, auditSession: a.auditSession)
        let f = try BAT102Fixture(console: BAT102Console(uid: a.uid, generation: 1, fresh: true),
                                  allowlistedPeers: [a, background], authorizedUIDs: [a.uid, b.uid])
        let s = try f.open(a)
        try f.setPreference("zh-Hant", for: a.uid, session: s, peer: a)
        let first = try f.prepare(f.request(s), session: s, peer: a)
        try f.dispatch(first, peer: a)
        try f.acknowledge(first)
        XCTAssertNotNil(try f.confirm(first, matches: true))
        let token = try f.prepare(f.request(s, sequence: 2), session: s, peer: a)
        for event in [background, BAT102Peer(uid: a.uid, pid: a.pid, auditSession: 99)] {
            f.logout(event)
            XCTAssertEqual(try f.preference(for: a.uid, session: s, peer: a), "zh-Hant")
            XCTAssertEqual(f.target(for: a), 1)
            XCTAssertEqual(f.target(for: background), 1)
            XCTAssertEqual(f.diagnostics().phase, .prepared)
            XCTAssertTrue(f.diagnostics().writerHeld)
            XCTAssertEqual(f.diagnostics().admittedCount, 2)
            assertSafety(f, dispatches: 1)
        }
        expectDenied(.denied) { _ = try f.open(background) }
        try f.dispatch(token, peer: a)
        f.logout(background)
        XCTAssertEqual(f.diagnostics().phase, .dispatched)
        XCTAssertTrue(f.diagnostics().writerHeld)
        XCTAssertEqual(f.target(for: a), 1)
        assertSafety(f, dispatches: 2)
        try f.acknowledge(token)
        f.logout(background)
        XCTAssertEqual(f.diagnostics().phase, .acknowledged)
        XCTAssertEqual(try f.preference(for: a.uid, session: s, peer: a), "zh-Hant")
        XCTAssertEqual(f.target(for: a), 1)
        XCTAssertNotNil(try f.confirm(token, matches: true))
        XCTAssertEqual(f.target(for: a), 2)
        XCTAssertFalse(f.diagnostics().writerHeld)
        assertSafety(f, dispatches: 2)
    }

    // BAT102-AC-026 partial: verified target survives disconnect/logout/sleep.
    // Durable restart and persistence of revision are separate acceptance work.
    func testVerifiedTargetUnchangedAcrossLogoutAndSleepWake() throws {
        let f = try fixture()
        let old = try f.open(a)
        let token = try f.prepare(f.request(old), session: old, peer: a)
        try f.dispatch(token, peer: a)
        try f.acknowledge(token)
        XCTAssertNotNil(try f.confirm(token, matches: true))
        f.logout(a)
        f.setConsole(BAT102Console(uid: nil, generation: 2, fresh: false))
        f.sleep()
        f.wake()
        f.setConsole(BAT102Console(uid: b.uid, generation: 4, fresh: true))
        _ = try f.open(b)
        XCTAssertEqual(f.target(for: a), 1)
        XCTAssertEqual(f.target(for: b), 1)
        XCTAssertEqual(f.diagnostics().phase, .verified)
        XCTAssertFalse(f.diagnostics().writerHeld)
        assertSafety(f, dispatches: 1)
    }

    // BAT102-AC-035 partial: reconnect does not replay pending or completed
    // requests; UI-process restart and durable recovery query remain separate.
    func testReconnectNeverReplaysOldMutation() throws {
        for dispatched in [false, true] {
            let f = try fixture()
            let old = try f.open(a)
            let id = UUID()
            let bytes = try f.request(old, id: id)
            let token = try f.prepare(bytes, session: old, peer: a)
            if dispatched { try f.dispatch(token, peer: a) }
            f.disconnect(old)
            expectDenied(.staleSession) { _ = try f.prepare(bytes, session: old, peer: a) }
            if dispatched {
                XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
                expectDenied(.reviewRequired) { _ = try f.open(a) }
            } else {
                XCTAssertEqual(f.diagnostics().phase, .abortedBeforeDispatch)
                let fresh = try f.open(a)
                XCTAssertNotEqual(old.grant.nonce, fresh.grant.nonce)
                XCTAssertThrowsError(try f.prepare(f.request(fresh, id: id), session: fresh, peer: a)) {
                    XCTAssertEqual($0 as? OfflineWriterError, .replay)
                }
            }
            XCTAssertEqual(f.diagnostics().admittedCount, 1)
            XCTAssertEqual(f.targetRevision, 0)
            assertSafety(f, dispatches: dispatched ? 1 : 0)
        }
    }
    // R13: reconnect after terminal success, or after acknowledgement without
    // verified readback. No real UI process or XPC transport is involved.
    func testReconnectAfterVerifiedOrAcknowledgedNeverReplays() throws {
        for verified in [true, false] {
            let f = try fixture()
            let old = try f.open(a)
            let id = UUID()
            let bytes = try f.request(old, id: id)
            let token = try f.prepare(bytes, session: old, peer: a)
            try f.dispatch(token, peer: a)
            try f.acknowledge(token)
            if verified { XCTAssertNotNil(try f.confirm(token, matches: true)) }
            f.disconnect(old)
            expectDenied(.staleSession) { _ = try f.prepare(bytes, session: old, peer: a) }
            expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
            XCTAssertEqual(f.target(for: a), verified ? 1 : 0)
            XCTAssertEqual(f.diagnostics().admittedCount, 1)
            assertSafety(f, dispatches: 1)
            if verified {
                XCTAssertEqual(f.diagnostics().phase, .verified)
                let fresh = try f.open(a)
                XCTAssertNotEqual(fresh.grant.sessionID, old.grant.sessionID)
                XCTAssertThrowsError(try f.prepare(bytes, session: fresh, peer: a)) {
                    XCTAssertEqual($0 as? OfflineSessionError, .wrongSession)
                }
                let next = try f.open(a)
                XCTAssertThrowsError(try f.prepare(f.request(next, id: id), session: next, peer: a)) {
                    XCTAssertEqual($0 as? OfflineWriterError, .replay)
                }
                XCTAssertEqual(f.target(for: a), 1)
                XCTAssertEqual(f.diagnostics().admittedCount, 1)
                assertSafety(f, dispatches: 1)
                let valid = try f.prepare(f.request(next), session: next, peer: a)
                try f.dispatch(valid, peer: a)
                try f.acknowledge(valid)
                XCTAssertNotNil(try f.confirm(valid, matches: true))
                XCTAssertEqual(f.target(for: a), 2)
                XCTAssertFalse(f.diagnostics().writerHeld)
                assertSafety(f, dispatches: 2)
            } else {
                XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
                expectDenied(.reviewRequired) { _ = try f.open(a) }
                XCTAssertNil(try f.confirm(token, matches: true))
                XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
                XCTAssertTrue(f.diagnostics().writerHeld)
                XCTAssertEqual(f.target(for: a), 0)
                XCTAssertEqual(f.diagnostics().admittedCount, 1)
                assertSafety(f, dispatches: 1)
            }
        }
    }

    // BAT102-AC-008/030 partial: synthetic host binding, not journal migration.
    func testForeignHostAndChangedHostGenerationDenyMutation() throws {
        let host = BAT102Host(id: UUID(), generation: 1)
        let console = BAT102Console(uid: a.uid, generation: 1, fresh: true)
        let first = try BAT102Fixture(console: console, allowlistedPeers: [a],
                                      authorizedUIDs: [a.uid], host: host)
        let second = try BAT102Fixture(console: console, allowlistedPeers: [a],
                                       authorizedUIDs: [a.uid])
        let old = try first.open(a)
        let bytes = try first.request(old)
        expectDenied(.staleSession) { _ = try second.prepare(bytes, session: old, peer: a) }
        XCTAssertEqual(second.diagnostics().admittedCount, 0)
        assertSafety(second, dispatches: 0)
        let token = try first.prepare(bytes, session: old, peer: a)
        first.observeHost(BAT102Host(id: host.id, generation: 2))
        expectDenied(.staleSession) { try first.dispatch(token, peer: a) }
        first.observeHost(host)
        expectDenied(.denied) { _ = try first.open(a) }
        XCTAssertEqual(first.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertEqual(first.targetRevision, 0)
        assertSafety(first, dispatches: 0)
    }

    func testHostMismatchAfterDispatchRetainsReview() throws {
        let f = try fixture()
        let old = try f.open(a)
        let token = try f.prepare(f.request(old), session: old, peer: a)
        try f.dispatch(token, peer: a)
        f.observeHost(BAT102Host(id: UUID(), generation: 1))
        XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(f.diagnostics().writerHeld)
        expectDenied(.denied) { _ = try f.open(a) }
        try f.acknowledge(token)
        XCTAssertNil(try f.confirm(token, matches: true))
        XCTAssertEqual(f.targetRevision, 0)
        assertSafety(f, dispatches: 1)
    }

    // BAT102-AC-022 partial: synthetic restart invalidates all old handles.
    func testServiceGenerationRestartRequiresFreshHandshake() throws {
        let f = try fixture()
        let old = try f.open(a)
        let id = UUID()
        let bytes = try f.request(old, id: id)
        _ = try f.prepare(bytes, session: old, peer: a)
        f.restartService()
        expectDenied(.denied) { _ = try f.open(a) }
        f.setConsole(BAT102Console(uid: a.uid, generation: 2, fresh: true))
        expectDenied(.staleSession) { _ = try f.prepare(bytes, session: old, peer: a) }
        let fresh = try f.open(a)
        XCTAssertNotEqual(old.serviceGeneration, fresh.serviceGeneration)
        XCTAssertNotEqual(old.grant.sessionID, fresh.grant.sessionID)
        XCTAssertNotEqual(old.grant.nonce, fresh.grant.nonce)
        XCTAssertThrowsError(try f.prepare(f.request(fresh, id: id), session: fresh, peer: a)) {
            XCTAssertEqual($0 as? OfflineWriterError, .replay)
        }
        XCTAssertEqual(f.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertEqual(f.targetRevision, 0)
        assertSafety(f, dispatches: 0)
    }

    // BAT102-AC-031: explicit incompatible versions, never fallback.
    func testServiceAndProtocolVersionMismatchRejectsAdmission() throws {
        let f = try fixture()
        for version: UInt16 in [0, 1, 3, UInt16.max] {
            expectDenied(.incompatibleVersion) { _ = try f.open(a, protocolVersion: version) }
        }
        let old = try f.open(a)
        let token = try f.prepare(f.request(old), session: old, peer: a)
        f.changeServiceVersion(3)
        expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
        expectDenied(.incompatibleVersion) { _ = try f.open(a) }
        f.changeServiceVersion(2)
        let fresh = try f.open(a)
        XCTAssertNotEqual(old.grant.sessionID, fresh.grant.sessionID)
        XCTAssertEqual(f.diagnostics().phase, .abortedBeforeDispatch)
        assertSafety(f, dispatches: 0)
    }

    // BAT102-AC-013/033: concurrent callers, serialized fixture event order.
    // The lock is solely a test gate, not a new production coordinator.
    private final class RaceGate: @unchecked Sendable {
        private let lock = NSLock()
        private let fixture: BAT102Fixture
        private var failures: [String] = []
        private var handoverAdmitted = false
        init(_ fixture: BAT102Fixture) { self.fixture = fixture }

        func dispatch(_ token: OfflineWriterToken, peer: BAT102Peer) {
            lock.lock()
            defer { lock.unlock() }
            do { try fixture.dispatch(token, peer: peer) }
            catch BAT102FixtureError.staleSession { }
            catch { failures.append("dispatch: \(error)") }
        }

        func switchAndPrepare(_ peer: BAT102Peer) {
            lock.lock()
            defer { lock.unlock() }
            fixture.setConsole(BAT102Console(uid: peer.uid, generation: 2, fresh: true))
            do {
                let session = try fixture.open(peer)
                _ = try fixture.prepare(fixture.request(session), session: session, peer: peer)
                handoverAdmitted = true
            } catch BAT102FixtureError.reviewRequired { }
            catch { failures.append("handover: \(error)") }
        }

        func snapshot() -> (Bool, [String]) {
            lock.lock()
            defer { lock.unlock() }
            return (handoverAdmitted, failures)
        }
    }

    func testConcurrentSwitchAndDispatchNeverAdmitTwoWriters() throws {
        let first = a, next = b
        for _ in 0..<16 {
            let f = try fixture()
            let old = try f.open(first)
            let token = try f.prepare(f.request(old), session: old, peer: first)
            let gate = RaceGate(f)
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                if index == 0 { gate.dispatch(token, peer: first) }
                else { gate.switchAndPrepare(next) }
            }
            let (admitted, failures) = gate.snapshot()
            XCTAssertTrue(failures.isEmpty, failures.joined(separator: ", "))
            let state = f.diagnostics()
            if admitted {
                XCTAssertEqual(state.phase, .prepared)
                XCTAssertEqual(state.admittedCount, 2)
                assertSafety(f, dispatches: 0)
            } else {
                XCTAssertEqual(state.phase, .reviewRequired)
                XCTAssertEqual(state.admittedCount, 1)
                assertSafety(f, dispatches: 1)
            }
            XCTAssertTrue(state.writerHeld)
            XCTAssertEqual(f.targetRevision, 0)
            expectDenied(.staleSession) { try f.dispatch(token, peer: first) }
        }
    }
    // R15: two concurrent callers with explicitly ordered entry into the
    // test-only gate. Bounded waits turn scheduling failures into test failures.
    // This proves both serializations, not production service synchronization.
    func testOrderedConcurrentSwitchAndDispatchBothOutcomes() throws {
        let first = a, next = b
        for switchFirst in [true, false] {
            let f = try fixture()
            let old = try f.open(first)
            let token = try f.prepare(f.request(old), session: old, peer: first)
            let gate = RaceGate(f)
            let queue = DispatchQueue(label: "BAT102.ordered", attributes: .concurrent)
            let group = DispatchGroup()
            let ready = DispatchSemaphore(value: 0)
            let firstDone = DispatchSemaphore(value: 0)
            queue.async(group: group) {
                ready.signal()
                guard firstDone.wait(timeout: .now() + 5) == .success else {
                    XCTFail("ordered first caller timed out")
                    return
                }
                if switchFirst { gate.dispatch(token, peer: first) }
                else { gate.switchAndPrepare(next) }
            }
            queue.async(group: group) {
                defer { firstDone.signal() }
                guard ready.wait(timeout: .now() + 5) == .success else {
                    XCTFail("second caller did not become ready")
                    return
                }
                if switchFirst { gate.switchAndPrepare(next) }
                else { gate.dispatch(token, peer: first) }
            }
            guard group.wait(timeout: .now() + 15) == .success else {
                XCTFail("ordered callers did not finish")
                return
            }
            let (admitted, failures) = gate.snapshot()
            XCTAssertTrue(failures.isEmpty, failures.joined(separator: ", "))
            XCTAssertEqual(admitted, switchFirst)
            let state = f.diagnostics()
            XCTAssertEqual(state.phase, switchFirst ? .prepared : .reviewRequired)
            XCTAssertEqual(state.admittedCount, switchFirst ? 2 : 1)
            XCTAssertTrue(state.writerHeld)
            XCTAssertEqual(f.target(for: first), 0)
            XCTAssertEqual(f.target(for: next), 0)
            expectDenied(.staleSession) { try f.dispatch(token, peer: first) }
            assertSafety(f, dispatches: switchFirst ? 0 : 1)
            if !switchFirst {
                expectDenied(.reviewRequired) { _ = try f.open(next) }
                try f.acknowledge(token)
                XCTAssertNil(try f.confirm(token, matches: true))
                XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
                XCTAssertEqual(f.targetRevision, 0)
                assertSafety(f, dispatches: 1)
            }
        }
    }

    // R04: actual current-UID durable store, fresh coordinator instances.
    // No OS service restart, real native state, or anti-rollback guarantee.
    private func durableDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func durableOwner(_ dir: URL, owner: OfflineFixtureRecoveryOwner,
                              mode: OfflineStoreMode) throws -> OfflineSingleWriterCoordinator {
        try OfflineSingleWriterCoordinator(simulationAllowed: true, directory: dir,
            expectedStoreID: owner.storeID, mode: mode, recoveryOwner: owner)
    }

    private func durableFixture(_ c: OfflineSingleWriterCoordinator, host: BAT102Host,
                                peer: BAT102Peer, generation: UInt64,
                                journalOrigin: BAT102Host? = nil) throws -> BAT102Fixture {
        try BAT102Fixture(console: BAT102Console(uid: peer.uid, generation: generation, fresh: true),
                          allowlistedPeers: [a, b], authorizedUIDs: [a.uid, b.uid], host: host,
                          serviceGeneration: generation, journalOrigin: journalOrigin ?? host,
                          durableCoordinator: c)
    }

    private func history(_ c: OfflineSingleWriterCoordinator,
                         owner: OfflineFixtureRecoveryOwner, id: UUID,
                         now: TimeInterval = 0) throws -> OfflineIPCResult {
        let h = try c.registerRecovery(owner: owner, now: now)
        defer { c.close(h) }
        let grant = try c.openRecovery(h, now: now)
        let request = try OfflineIPCRequest(requestID: UUID(), sessionID: grant.sessionID,
            nonce: grant.nonce, sequence: 1, command: .recoveryLookup(id))
        let reply = try c.recoveryQuery(OfflineIPCCodec.encodeRequest(request), on: h, now: now)
        XCTAssertFalse(reply.executionAuthorized)
        return reply.result
    }

    // BAT102-AC-022/023/024/025: new fixture owner after durable cut.
    // AC-023 remains partial: prepared checkpoint lacks independent freshness
    // evidence, so preserve reviewRequired rather than authorize abort on reopen.
    func testDurableUnfinishedCutsBlockHandoverAndNeverReplay() throws {
        for cut in [OfflineWriterPhase.prepared, .dispatched, .acknowledged] {
            let dir = try durableDirectory(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
            let host = BAT102Host(id: UUID(), generation: 1), id = UUID()
            let old: BAT102Fixture.Session
            let oldToken: OfflineWriterToken
            let oldBytes: Data
            do {
                let c = try durableOwner(dir, owner: owner, mode: .provisionNew)
                let f = try durableFixture(c, host: host, peer: a, generation: 1)
                old = try f.open(a)
                oldBytes = try f.request(old, id: id)
                oldToken = try f.prepare(oldBytes, session: old, peer: a)
                if cut != .prepared { try f.dispatch(oldToken, peer: a) }
                if cut == .acknowledged { try f.acknowledge(oldToken) }
                XCTAssertEqual(f.diagnostics().phase, cut)
                assertSafety(f, dispatches: cut == .prepared ? 0 : 1)
            }
            let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
            let before = try Data(contentsOf: file)
            let c = try durableOwner(dir, owner: owner, mode: .reopenExisting)
            let f = try durableFixture(c, host: host, peer: b, generation: 2)
            XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
            XCTAssertTrue(f.diagnostics().writerHeld)
            expectDenied(.staleSession) { _ = try f.prepare(oldBytes, session: old, peer: a) }
            expectDenied(.staleSession) { try f.dispatch(oldToken, peer: a) }
            expectDenied(.reviewRequired) { _ = try f.open(b) }
            // Fresh raw fixture connection still cannot reuse the old session.
            let h = try c.register(scope: .simulation, now: 0)
            let g = try c.open(h, now: 0)
            XCTAssertNotEqual(g.sessionID, old.grant.sessionID)
            XCTAssertNotEqual(g.nonce, old.grant.nonce)
            XCTAssertThrowsError(try c.prepare(oldBytes, on: h, now: 0)) {
                XCTAssertEqual($0 as? OfflineSessionError, .wrongSession)
            }
            c.close(h)
            XCTAssertEqual(try history(c, owner: owner, id: id), .reviewRequired)
            XCTAssertEqual(f.diagnostics().admittedCount, 1)
            XCTAssertFalse(f.diagnostics().storageFaultLatched)
            XCTAssertNil(f.target(for: b))
            XCTAssertEqual(try Data(contentsOf: file), before)
            assertSafety(f, dispatches: 0)
        }
    }

    // BAT102-AC-026/035: terminal history survives new owner, old mutation
    // never replayed; no current target inferred from the historical record.
    func testDurableTerminalHistoryIsReadOnlyAcrossUserHandover() throws {
        for verified in [false, true] {
            let dir = try durableDirectory(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
            let host = BAT102Host(id: UUID(), generation: 1), id = UUID()
            let old: BAT102Fixture.Session
            do {
                let c = try durableOwner(dir, owner: owner, mode: .provisionNew)
                let f = try durableFixture(c, host: host, peer: a, generation: 1)
                old = try f.open(a)
                let token = try f.prepare(f.request(old, id: id), session: old, peer: a)
                if verified {
                    try f.dispatch(token, peer: a)
                    try f.acknowledge(token)
                    XCTAssertNotNil(try f.confirm(token, matches: true))
                } else { f.logout(a) }
                XCTAssertEqual(f.diagnostics().phase, verified ? .verified : .abortedBeforeDispatch)
            }
            let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
            let before = try Data(contentsOf: file)
            let c = try durableOwner(dir, owner: owner, mode: .reopenExisting)
            let f = try durableFixture(c, host: host, peer: b, generation: 2)
            XCTAssertEqual(try history(c, owner: owner, id: id), .syntheticHistory)
            XCTAssertEqual(f.diagnostics().phase, verified ? .verified : .abortedBeforeDispatch)
            let fresh = try f.open(b)
            XCTAssertNotEqual(fresh.grant.sessionID, old.grant.sessionID)
            XCTAssertThrowsError(try f.prepare(f.request(fresh, id: id), session: fresh, peer: b)) {
                XCTAssertEqual($0 as? OfflineWriterError, .replay)
            }
            XCTAssertEqual(f.diagnostics().admittedCount, 1)
            XCTAssertFalse(f.diagnostics().writerHeld)
            XCTAssertNil(f.target(for: b))
            XCTAssertEqual(try Data(contentsOf: file), before)
            assertSafety(f, dispatches: 0)
        }
    }

    // BAT102-AC-028: conflicting external target is injected, not observed
    // from hardware. Both pre/post handoff and verified history are covered.
    func testExternalConflictNeverOverwritesOrPublishesCachedTarget() throws {
        for cut in [OfflineWriterPhase.prepared, .dispatched, .verified] {
            let f = try fixture()
            let session = try f.open(a)
            let token = try f.prepare(f.request(session), session: session, peer: a)
            if cut != .prepared { try f.dispatch(token, peer: a) }
            if cut == .verified {
                try f.acknowledge(token)
                XCTAssertNotNil(try f.confirm(token, matches: true))
                XCTAssertEqual(f.target(for: a), 1)
            }
            f.observeExternalTargetConflict()
            XCTAssertNil(f.target(for: a))
            XCTAssertNil(f.target(for: b))
            expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
            switchToB(f)
            expectDenied(.reviewRequired) { _ = try f.open(b) }
            if cut == .dispatched {
                try f.acknowledge(token)
                XCTAssertNil(try f.confirm(token, matches: true))
            }
            let expected: OfflineWriterPhase = cut == .prepared ? .abortedBeforeDispatch :
                (cut == .verified ? .verified : .reviewRequired)
            XCTAssertEqual(f.diagnostics().phase, expected)
            XCTAssertEqual(f.targetRevision, cut == .verified ? 1 : 0)
            XCTAssertNil(f.target(for: b))
            assertSafety(f, dispatches: cut == .prepared ? 0 : 1)
        }
    }

    // BAT102-AC-032: missing, corrupt or older valid bytes while owner is live.
    // Valid rollback after owner teardown is NOT detected by this store.
    func testJournalFaultBlocksHandoverWithoutRepairOrDispatch() throws {
        for variant in 0..<3 {
            let dir = try durableDirectory(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
            let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
            let host = BAT102Host(id: UUID(), generation: 1)
            do {
                let c = try durableOwner(dir, owner: owner, mode: .provisionNew)
                let initial = try Data(contentsOf: file)
                let f = try durableFixture(c, host: host, peer: a, generation: 1)
                let s = try f.open(a)
                let id = UUID()
                let token = try f.prepare(f.request(s, id: id), session: s, peer: a)
                let changed: Data? = variant == 0 ? nil : (variant == 1 ? Data("{}".utf8) : initial)
                if let changed {
                    XCTAssertNotEqual(try Data(contentsOf: file), changed)
                    try changed.write(to: file)
                } else { try FileManager.default.removeItem(at: file) }
                XCTAssertThrowsError(try f.dispatch(token, peer: a)) {
                    XCTAssertEqual($0 as? OfflineWriterError, .storageFailure)
                }
                XCTAssertTrue(f.diagnostics().storageFaultLatched)
                XCTAssertTrue(f.diagnostics().writerHeld)
                switchToB(f)
                expectDenied(.reviewRequired) { _ = try f.open(b) }
                XCTAssertEqual(try history(c, owner: owner, id: id, now: 1), .unavailable)
                if let changed { XCTAssertEqual(try Data(contentsOf: file), changed) }
                else { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
                XCTAssertEqual(f.diagnostics().admittedCount, 1)
                XCTAssertNil(f.target(for: b))
                assertSafety(f, dispatches: 0)
            }
            if variant != 2 {
                XCTAssertThrowsError(try durableOwner(dir, owner: owner, mode: .reopenExisting)) {
                    XCTAssertEqual($0 as? OfflineWriterError, .storageFailure)
                }
            } else {
                // Documented limitation: a valid older checkpoint can pass
                // reopen; do not attempt mutation or label it trustworthy.
                let c = try durableOwner(dir, owner: owner, mode: .reopenExisting)
                XCTAssertEqual(c.diagnostics().admittedCount, 0)
                XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
                XCTAssertFalse(c.diagnostics().productionAvailable)
            }
        }
    }
    // R06 / AC-002: private preference caller and subject must match.
    func testPrivatePreferencesDenyForeignAndRevokedCapabilities() throws {
        let f = try fixture()
        let first = try f.open(a)
        try f.setPreference("A-private", for: a.uid, session: first, peer: a)
        expectDenied(.denied) { _ = try f.preference(for: b.uid, session: first, peer: a) }
        expectDenied(.denied) { try f.setPreference("bad", for: b.uid, session: first, peer: a) }
        expectDenied(.staleSession) { _ = try f.preference(for: a.uid, session: first, peer: b) }
        switchToB(f)
        let second = try f.open(b)
        XCTAssertNil(try f.preference(for: b.uid, session: second, peer: b))
        try f.setPreference("B-private", for: b.uid, session: second, peer: b)
        expectDenied(.denied) { _ = try f.preference(for: a.uid, session: second, peer: b) }
        expectDenied(.denied) { try f.setPreference("bad", for: a.uid, session: second, peer: b) }
        expectDenied(.staleSession) { _ = try f.preference(for: a.uid, session: first, peer: a) }
        f.setConsole(BAT102Console(uid: a.uid, generation: 3, fresh: true))
        let fresh = try f.open(a)
        XCTAssertEqual(try f.preference(for: a.uid, session: fresh, peer: a), "A-private")
        f.setConsole(BAT102Console(uid: b.uid, generation: 4, fresh: true))
        let last = try f.open(b)
        XCTAssertEqual(try f.preference(for: b.uid, session: last, peer: b), "B-private")
        XCTAssertEqual(f.targetRevision, 0)
        XCTAssertEqual(f.diagnostics().admittedCount, 0)
        assertSafety(f, dispatches: 0)
    }

    // AC-012: wrong nonce with otherwise fresh session ID and request.
    func testOldNonceCannotAuthenticateNewUserAndRevokesCapability() throws {
        let f = try fixture()
        let first = try f.open(a)
        switchToB(f)
        let second = try f.open(b)
        try f.setPreference("B-private", for: b.uid, session: second, peer: b)
        let bad = try f.request(second, nonce: first.grant.nonce)
        XCTAssertThrowsError(try f.prepare(bad, session: second, peer: b)) {
            XCTAssertEqual($0 as? OfflineSessionError, .wrongNonce)
        }
        expectDenied(.staleSession) { _ = try f.preference(for: b.uid, session: second, peer: b) }
        expectDenied(.staleSession) { _ = try f.prepare(f.request(second), session: second, peer: b) }
        let fresh = try f.open(b)
        XCTAssertNotEqual(second.grant.nonce, fresh.grant.nonce)
        XCTAssertEqual(try f.preference(for: b.uid, session: fresh, peer: b), "B-private")
        XCTAssertEqual(f.diagnostics().admittedCount, 0)
        XCTAssertEqual(f.targetRevision, 0)
        assertSafety(f, dispatches: 0)
    }

    // AC-012: sequence and request ID errors isolated from wrong nonce/session.
    func testDuplicateRequestAndOutOfOrderSequenceNeverDispatch() throws {
        let f = try fixture()
        let s = try f.open(a)
        let id = UUID()
        let data = try f.request(s, id: id)
        let token = try f.prepare(data, session: s, peer: a)
        try f.dispatch(token, peer: a)
        try f.acknowledge(token)
        XCTAssertNotNil(try f.confirm(token, matches: true))
        XCTAssertThrowsError(try f.prepare(data, session: s, peer: a)) {
            XCTAssertEqual($0 as? OfflineSessionError, .replay)
        }
        for sequence: UInt64 in [1, 3, UInt64.max] {
            XCTAssertThrowsError(try f.prepare(f.request(s, sequence: sequence), session: s, peer: a)) {
                XCTAssertEqual($0 as? OfflineSessionError, .invalidSequence)
            }
        }
        XCTAssertEqual(f.targetRevision, 1)
        XCTAssertEqual(f.diagnostics().admittedCount, 1)
        XCTAssertFalse(f.diagnostics().writerHeld)
        assertSafety(f, dispatches: 1)
        let next = try f.prepare(f.request(s, sequence: 2), session: s, peer: a)
        XCTAssertFalse(next === token)
        XCTAssertEqual(f.diagnostics().admittedCount, 2)
        XCTAssertEqual(f.diagnostics().phase, .prepared)
        assertSafety(f, dispatches: 1)
    }

    // AC-018/029: all active handles revoked even when UID allowlist unchanged.
    func testConsoleLossOrEpochChangeRevokesAllActiveHandles() throws {
        for loseConsole in [true, false] {
            let f = try fixture()
            let sessions = try (0..<3).map { _ in try f.open(a) }
            let token = try f.prepare(f.request(sessions[0]), session: sessions[0], peer: a)
            if loseConsole {
                f.setConsole(BAT102Console(uid: nil, generation: 2, fresh: false))
                expectDenied(.denied) { _ = try f.open(a) }
            } else { f.advanceAuthorizationEpoch() }
            for old in sessions {
                expectDenied(.staleSession) { _ = try f.prepare(f.request(old), session: old, peer: a) }
                expectDenied(.staleSession) { _ = try f.preference(for: a.uid, session: old, peer: a) }
            }
            expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
            XCTAssertEqual(f.diagnostics().phase, .abortedBeforeDispatch)
            XCTAssertFalse(f.diagnostics().writerHeld)
            if loseConsole {
                f.setConsole(BAT102Console(uid: a.uid, generation: 3, fresh: true))
            }
            let fresh = try f.open(a)
            XCTAssertFalse(sessions.contains { $0.grant.sessionID == fresh.grant.sessionID })
            if !loseConsole {
                XCTAssertNotEqual(fresh.authorizationEpoch, sessions[0].authorizationEpoch)
            }
            XCTAssertEqual(f.diagnostics().admittedCount, 1)
            XCTAssertEqual(f.targetRevision, 0)
            assertSafety(f, dispatches: 0)
        }
    }

    // AC-013: competing synthetic UIDs with a fixed current console A.
    // Unlike the switch/dispatch race, both callers request new admission.
    private final class AdmissionGate: @unchecked Sendable {
        private let lock = NSLock()
        private let fixture: BAT102Fixture
        private var results: [UInt32: String] = [:]
        init(_ fixture: BAT102Fixture) { self.fixture = fixture }

        func submit(_ peer: BAT102Peer) {
            lock.lock()
            defer { lock.unlock() }
            do {
                let session = try fixture.open(peer)
                _ = try fixture.prepare(fixture.request(session), session: session, peer: peer)
                results[peer.uid] = "admitted"
            } catch BAT102FixtureError.denied {
                results[peer.uid] = "denied"
            } catch {
                results[peer.uid] = "unexpected: \(error)"
            }
        }

        func snapshot() -> [UInt32: String] {
            lock.lock()
            defer { lock.unlock() }
            return results
        }
    }

    func testConcurrentDifferentUIDAdmissionOnlyConsoleUserAccepted() throws {
        let first = a, second = b
        for _ in 0..<16 {
            let f = try fixture()
            let gate = AdmissionGate(f)
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                gate.submit(index == 0 ? first : second)
            }
            XCTAssertEqual(gate.snapshot(), [first.uid: "admitted", second.uid: "denied"])
            XCTAssertEqual(f.diagnostics().admittedCount, 1)
            XCTAssertEqual(f.diagnostics().phase, .prepared)
            XCTAssertTrue(f.diagnostics().writerHeld)
            XCTAssertEqual(f.targetRevision, 0)
            assertSafety(f, dispatches: 0)
        }
    }

    // R07 / AC-030 partial: real storeID verification and synthetic host binding.
    func testDurableJournalRejectsWrongStoreIDAndSyntheticForeignHost() throws {
        let dir = try durableDirectory(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
        let origin = BAT102Host(id: UUID(), generation: 1), id = UUID()
        let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
        do {
            let c = try durableOwner(dir, owner: owner, mode: .provisionNew)
            let f = try durableFixture(c, host: origin, peer: a, generation: 1)
            let session = try f.open(a)
            _ = try f.prepare(f.request(session, id: id), session: session, peer: a)
            f.logout(a)
            XCTAssertEqual(f.diagnostics().phase, .abortedBeforeDispatch)
            assertSafety(f, dispatches: 0)
        }
        let before = try Data(contentsOf: file)
        let otherOwner = OfflineFixtureRecoveryOwner(storeID: UUID())
        XCTAssertThrowsError(try durableOwner(dir, owner: otherOwner, mode: .reopenExisting)) {
            XCTAssertEqual($0 as? OfflineWriterError, .storageFailure)
        }
        let c = try durableOwner(dir, owner: owner, mode: .reopenExisting)
        for foreign in [
            BAT102Host(id: UUID(), generation: 1),
            BAT102Host(id: origin.id, generation: 2)
        ] {
            let f = try durableFixture(c, host: foreign, peer: b, generation: 2,
                                       journalOrigin: origin)
            expectDenied(.denied) { _ = try f.open(b) }
            XCTAssertNil(f.target(for: b))
            XCTAssertEqual(f.diagnostics().admittedCount, 1)
            assertSafety(f, dispatches: 0)
        }
        let matching = try durableFixture(c, host: origin, peer: b, generation: 2,
                                          journalOrigin: origin)
        XCTAssertEqual(try history(c, owner: owner, id: id), .syntheticHistory)
        XCTAssertNil(matching.target(for: b))
        XCTAssertEqual(try Data(contentsOf: file), before)
        assertSafety(matching, dispatches: 0)
    }

    // R07 / AC-028 partial: independent test-driver observation, no native I/O.
    func testIndependentTargetOracleBlocksAdmissionAndPreparedDispatch() throws {
        for changeBeforeOpen in [true, false] {
            let oracle = BAT102IndependentTargetOracle()
            let f = try BAT102Fixture(
                console: BAT102Console(uid: a.uid, generation: 1, fresh: true),
                allowlistedPeers: [a, b], authorizedUIDs: [a.uid, b.uid],
                targetOracle: oracle)
            if changeBeforeOpen {
                oracle.externalUpdate(value: 55)
                expectDenied(.reviewRequired) { _ = try f.open(a) }
                XCTAssertEqual(f.diagnostics().admittedCount, 0)
            } else {
                let session = try f.open(a)
                let token = try f.prepare(f.request(session), session: session, peer: a)
                oracle.externalUpdate(value: 55)
                expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
                XCTAssertEqual(f.diagnostics().phase, .abortedBeforeDispatch)
                XCTAssertEqual(f.diagnostics().admittedCount, 1)
            }
            XCTAssertEqual(oracle.sample.value, 55)
            XCTAssertGreaterThan(oracle.reads, 1)
            XCTAssertNil(f.target(for: a))
            switchToB(f)
            expectDenied(.reviewRequired) { _ = try f.open(b) }
            XCTAssertEqual(f.targetRevision, 0)
            assertSafety(f, dispatches: 0)
        }
    }

    // R22 / AC-028: an already opened session must not admit a request
    // after an independent target changes away and back before prepare.
    func testIndependentTargetOracleRejectsPrePrepareABA() throws {
        let oracle = BAT102IndependentTargetOracle()
        let f = try BAT102Fixture(
            console: BAT102Console(uid: a.uid, generation: 1, fresh: true),
            allowlistedPeers: [a, b], authorizedUIDs: [a.uid, b.uid],
            targetOracle: oracle)
        let session = try f.open(a)
        try f.setPreference("zh-Hant", for: a.uid, session: session, peer: a)
        let bytes = try f.request(session)
        let baseline = oracle.sample
        oracle.externalUpdate(value: 42)
        oracle.externalUpdate(value: baseline.value)
        expectDenied(.staleSession) {
            _ = try f.prepare(bytes, session: session, peer: a)
        }
        expectDenied(.staleSession) {
            _ = try f.prepare(bytes, session: session, peer: a)
        }
        expectDenied(.staleSession) {
            _ = try f.preference(for: a.uid, session: session, peer: a)
        }
        expectDenied(.staleSession) {
            try f.setPreference("en", for: a.uid, session: session, peer: a)
        }
        expectDenied(.reviewRequired) { _ = try f.open(a) }
        switchToB(f)
        expectDenied(.reviewRequired) { _ = try f.open(b) }
        XCTAssertEqual(f.diagnostics().admittedCount, 0)
        XCTAssertFalse(f.diagnostics().writerHeld)
        XCTAssertNil(f.target(for: a))
        XCTAssertNil(f.target(for: b))
        XCTAssertEqual(f.targetRevision, 0)
        XCTAssertEqual(oracle.sample.value, baseline.value)
        XCTAssertEqual(oracle.sample.generation, baseline.generation + 2)
        assertSafety(f, dispatches: 0)
    }

    // R19 / AC-028: equal values cannot hide a changed generation before
    // admission or dispatch. This remains synthetic, not native readback.
    func testIndependentTargetOracleRejectsPreDispatchABA() throws {
        for changeBeforeOpen in [true, false] {
            let oracle = BAT102IndependentTargetOracle()
            let f = try BAT102Fixture(
                console: BAT102Console(uid: a.uid, generation: 1, fresh: true),
                allowlistedPeers: [a, b], authorizedUIDs: [a.uid, b.uid],
                targetOracle: oracle)
            let baseline = oracle.sample
            if changeBeforeOpen {
                oracle.externalUpdate(value: 42)
                oracle.externalUpdate(value: baseline.value)
                expectDenied(.reviewRequired) { _ = try f.open(a) }
                XCTAssertEqual(f.diagnostics().admittedCount, 0)
            } else {
                let session = try f.open(a)
                let token = try f.prepare(f.request(session), session: session, peer: a)
                oracle.externalUpdate(value: 42)
                oracle.externalUpdate(value: baseline.value)
                expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
                XCTAssertEqual(f.diagnostics().phase, .abortedBeforeDispatch)
                XCTAssertEqual(f.diagnostics().admittedCount, 1)
            }
            XCTAssertFalse(f.diagnostics().writerHeld)
            XCTAssertNil(f.target(for: a))
            XCTAssertNil(f.target(for: b))
            switchToB(f)
            expectDenied(.reviewRequired) { _ = try f.open(b) }
            XCTAssertEqual(f.targetRevision, 0)
            XCTAssertEqual(oracle.sample.value, baseline.value)
            XCTAssertEqual(oracle.sample.generation, baseline.generation + 2)
            assertSafety(f, dispatches: 0)
        }
    }

    // R20 / AC-028/034: ABA after dispatch but before ACK must
    // quarantine late evidence even when the final value equals the baseline.
    func testIndependentTargetOracleRejectsPreAcknowledgementABA() throws {
        let oracle = BAT102IndependentTargetOracle()
        let f = try BAT102Fixture(
            console: BAT102Console(uid: a.uid, generation: 1, fresh: true),
            allowlistedPeers: [a, b], authorizedUIDs: [a.uid, b.uid],
            targetOracle: oracle)
        let session = try f.open(a)
        let token = try f.prepare(f.request(session), session: session, peer: a)
        try f.dispatch(token, peer: a)
        let baseline = oracle.sample
        oracle.externalUpdate(value: 42)
        oracle.externalUpdate(value: baseline.value)
        XCTAssertEqual(oracle.sample.value, baseline.value)
        XCTAssertNotEqual(oracle.sample.generation, baseline.generation)
        try f.acknowledge(token)
        XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(f.diagnostics().writerHeld)
        XCTAssertNil(try f.confirm(token, matches: true))
        XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(f.diagnostics().writerHeld)
        XCTAssertNil(f.target(for: a))
        XCTAssertNil(f.target(for: b))
        XCTAssertEqual(f.targetRevision, 0)
        XCTAssertEqual(f.diagnostics().admittedCount, 1)
        switchToB(f)
        expectDenied(.reviewRequired) { _ = try f.open(b) }
        XCTAssertEqual(oracle.sample.value, baseline.value)
        XCTAssertEqual(oracle.sample.generation, baseline.generation + 2)
        assertSafety(f, dispatches: 1)
    }

    // R18 / AC-028/034: a target changing away and back after ACK
    // is still conflicting evidence because its independent generation changed.
    func testIndependentTargetOracleRejectsPostAcknowledgementABA() throws {
        let oracle = BAT102IndependentTargetOracle()
        let f = try BAT102Fixture(
            console: BAT102Console(uid: a.uid, generation: 1, fresh: true),
            allowlistedPeers: [a, b], authorizedUIDs: [a.uid, b.uid],
            targetOracle: oracle)
        let session = try f.open(a)
        let token = try f.prepare(f.request(session), session: session, peer: a)
        try f.dispatch(token, peer: a)
        try f.acknowledge(token)
        XCTAssertEqual(f.diagnostics().phase, .acknowledged)
        let baseline = oracle.sample
        oracle.externalUpdate(value: 42)
        oracle.externalUpdate(value: baseline.value)
        XCTAssertEqual(oracle.sample.value, baseline.value)
        XCTAssertNotEqual(oracle.sample.generation, baseline.generation)
        XCTAssertNil(try f.confirm(token, matches: true))
        XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(f.diagnostics().writerHeld)
        XCTAssertNil(f.target(for: a))
        XCTAssertNil(f.target(for: b))
        XCTAssertEqual(f.targetRevision, 0)
        XCTAssertEqual(f.diagnostics().admittedCount, 1)
        switchToB(f)
        expectDenied(.reviewRequired) { _ = try f.open(b) }
        XCTAssertEqual(oracle.sample.value, baseline.value)
        XCTAssertEqual(oracle.sample.generation, baseline.generation + 2)
        assertSafety(f, dispatches: 1)
    }

    // R24 / AC-028: verified history is not proof of the current target.
    // Independent synthetic ABA after confirmation must suppress publication.
    func testIndependentTargetOracleRejectsPostVerificationABA() throws {
        let oracle = BAT102IndependentTargetOracle()
        let f = try BAT102Fixture(
            console: BAT102Console(uid: a.uid, generation: 1, fresh: true),
            allowlistedPeers: [a, b], authorizedUIDs: [a.uid, b.uid],
            targetOracle: oracle)
        let session = try f.open(a)
        let token = try f.prepare(f.request(session), session: session, peer: a)
        try f.dispatch(token, peer: a)
        try f.acknowledge(token)
        XCTAssertNotNil(try f.confirm(token, matches: true))
        XCTAssertEqual(f.diagnostics().phase, .verified)
        XCTAssertEqual(f.target(for: a), 1)
        XCTAssertEqual(f.target(for: b), 1)
        let next = try f.open(a)
        let bytes = try f.request(next)
        let baseline = oracle.sample
        oracle.externalUpdate(value: 42)
        oracle.externalUpdate(value: baseline.value)
        XCTAssertNil(f.target(for: a))
        XCTAssertNil(f.target(for: b))
        expectDenied(.staleSession) {
            _ = try f.prepare(bytes, session: next, peer: a)
        }
        expectDenied(.staleSession) { try f.dispatch(token, peer: a) }
        expectDenied(.reviewRequired) { _ = try f.open(a) }
        switchToB(f)
        expectDenied(.reviewRequired) { _ = try f.open(b) }
        XCTAssertEqual(f.diagnostics().phase, .verified)
        XCTAssertEqual(f.diagnostics().admittedCount, 1)
        XCTAssertFalse(f.diagnostics().writerHeld)
        XCTAssertEqual(f.targetRevision, 1)
        XCTAssertNil(f.target(for: b))
        XCTAssertEqual(oracle.sample.value, baseline.value)
        XCTAssertEqual(oracle.sample.generation, baseline.generation + 2)
        assertSafety(f, dispatches: 1)
    }

    // R07 / AC-028/034: change after dispatch must quarantine late readback.
    func testIndependentTargetOracleQuarantinesLateReadback() throws {
        let oracle = BAT102IndependentTargetOracle()
        let f = try BAT102Fixture(
            console: BAT102Console(uid: a.uid, generation: 1, fresh: true),
            allowlistedPeers: [a, b], authorizedUIDs: [a.uid, b.uid],
            targetOracle: oracle)
        let session = try f.open(a)
        let token = try f.prepare(f.request(session), session: session, peer: a)
        try f.dispatch(token, peer: a)
        oracle.externalUpdate(value: 42)
        try f.acknowledge(token)
        XCTAssertNil(try f.confirm(token, matches: true))
        XCTAssertEqual(f.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(f.diagnostics().writerHeld)
        XCTAssertNil(f.target(for: a))
        XCTAssertEqual(f.targetRevision, 0)
        XCTAssertEqual(oracle.sample.value, 42)
        XCTAssertGreaterThan(oracle.reads, 2)
        switchToB(f)
        expectDenied(.reviewRequired) { _ = try f.open(b) }
        assertSafety(f, dispatches: 1)
    }
}
#endif

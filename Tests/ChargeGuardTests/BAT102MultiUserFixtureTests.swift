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
    private var sessions: [UUID: Session] = [:]
    private var pending: (token: OfflineWriterToken, session: Session)?
    private var preferences: [UInt32: String] = [:]
    private(set) var targetRevision = 0
    private(set) var now: TimeInterval = 0

    init(console: BAT102Console, allowlistedPeers: Set<BAT102Peer>,
         authorizedUIDs: Set<UInt32> = [],
         host: BAT102Host = BAT102Host(id: UUID(), generation: 1)) throws {
        self.host = host
        self.console = console
        self.allowlistedPeers = allowlistedPeers
        self.authorizedUIDs = authorizedUIDs
        coordinator = try OfflineSingleWriterCoordinator(simulationAllowed: true)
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

    private func allowed(_ peer: BAT102Peer) -> Bool {
        hostTrusted && !sleeping && console.fresh && console.uid == peer.uid &&
            allowlistedPeers.contains(peer) && authorizedUIDs.contains(peer.uid)
    }

    func open(_ peer: BAT102Peer, protocolVersion: UInt16 = 2) throws -> Session {
        guard allowed(peer) else { throw BAT102FixtureError.denied }
        guard protocolVersion == 2, serviceVersion == 2 else {
            throw BAT102FixtureError.incompatibleVersion
        }
        guard coordinator.diagnostics().phase != .reviewRequired else {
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
        guard allowed(peer), session.fixturePeerIdentity == peer,
              session.console == console, session.authorizationEpoch == epoch,
              session.powerGeneration == powerGeneration,
              session.host == host, session.serviceGeneration == serviceGeneration,
              session.protocolVersion == 2, serviceVersion == 2,
              let current = sessions[session.grant.sessionID],
              current.connection === session.connection
        else { throw BAT102FixtureError.staleSession }
    }

    func request(_ session: Session, sequence: UInt64 = 1, id: UUID = UUID()) throws -> Data {
        try OfflineIPCCodec.encodeRequest(OfflineIPCRequest(requestID: id,
            sessionID: session.grant.sessionID, nonce: session.grant.nonce,
            sequence: sequence, command: .mockOperation(.hysteresis)))
    }

    func prepare(_ data: Data, session: Session, peer: BAT102Peer) throws -> OfflineWriterToken {
        try validate(session, peer: peer)
        let token = try coordinator.prepare(data, on: session.connection, now: now)
        pending = (token, session)
        return token
    }

    func dispatch(_ token: OfflineWriterToken, peer: BAT102Peer) throws {
        guard let pending, pending.token === token else { throw BAT102FixtureError.staleSession }
        try validate(pending.session, peer: peer)
        try coordinator.dispatch(token, now: now)
    }

    // Synthetic executor evidence only. A late ACK cannot clear the review gate.
    func acknowledge(_ token: OfflineWriterToken) throws {
        try coordinator.acknowledge(token, succeeded: true, now: now)
    }

    func confirm(_ token: OfflineWriterToken, matches: Bool) throws -> OfflineIPCReply? {
        let reply = try coordinator.confirm(token, matches: matches, now: now)
        if reply != nil {
            targetRevision += 1
            pending = nil
        }
        return reply
    }

    func target(for _: BAT102Peer) -> Int { targetRevision }
    func preference(for peer: BAT102Peer) -> String? { preferences[peer.uid] }
    func setPreference(_ value: String, for peer: BAT102Peer) {
        preferences[peer.uid] = value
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
        f.setPreference("zh-Hant", for: a)
        f.setPreference("en", for: b)
        let s = try f.open(a)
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
        XCTAssertEqual(f.preference(for: a), "zh-Hant")
        XCTAssertEqual(f.preference(for: b), "en")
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
}
#endif

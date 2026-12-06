import Foundation
import XCTest
import ChargeGuardIPC
@testable import ChargeGuardHelperCore

#if os(macOS)
private enum BAT102FixtureAdmissionError: Error, Equatable {
    case denied
}

private enum BAT102ConsoleObservation: Equatable {
    case fresh(uid: UInt32, generation: UInt64)
    case stale(uid: UInt32, generation: UInt64)
    case none(generation: UInt64)
    case unknown(generation: UInt64)
}

private struct BAT102SyntheticPeer: Equatable {
    let uid: UInt32
    let pid: Int32
    let auditSessionID: UInt32
    let signingLabel: String
}

private struct BAT102SessionBinding {
    let hostID: UUID
    let hostGeneration: UInt64
    let daemonGeneration: UInt64
    let authorizationEpoch: UInt64
    let powerGeneration: UInt64
    let consoleUID: UInt32
    let consoleGeneration: UInt64
    let protocolVersion: Int
}

private struct BAT102AuthorizedSession {
    let peer: BAT102SyntheticPeer
    let connection: OfflineFixtureConnection
    let grant: OfflineSessionGrant
    let binding: BAT102SessionBinding
}

// Synthetic event/evidence harness only. It does not query OS identity,
// console sessions, XPC, launchd or any production authorization provider.
private final class BAT102GenerationFixture {
    let coordinator: OfflineSingleWriterCoordinator
    private(set) var hostID: UUID
    private(set) var hostGeneration: UInt64 = 1
    private(set) var daemonGeneration: UInt64 = 1
    private(set) var authorizationEpoch: UInt64 = 1
    private(set) var powerGeneration: UInt64 = 1
    private(set) var consoleObservation: BAT102ConsoleObservation =
        .fresh(uid: 501, generation: 1)
    private(set) var protocolVersion = 2
    private(set) var authorizedUIDs = Set<UInt32>()
    private(set) var allowedSigningLabels: Set<String> = ["chargeguard.fixture.allowed"]
    private(set) var registeredConnectionCount = 0
    private var peerEvidence: [ObjectIdentifier: BAT102SyntheticPeer] = [:]

    init(coordinator: OfflineSingleWriterCoordinator, hostID: UUID = UUID()) {
        self.coordinator = coordinator
        self.hostID = hostID
    }

    func setAuthorization(_ allowed: Bool, for uid: UInt32) {
        if allowed { authorizedUIDs.insert(uid) }
        else { authorizedUIDs.remove(uid) }
        authorizationEpoch += 1
        coordinator.revokeAll()
    }

    func setConsoleObservation(_ observation: BAT102ConsoleObservation) {
        consoleObservation = observation
        coordinator.revokeAll()
    }

    func setProtocolVersion(_ version: Int) {
        protocolVersion = version
        coordinator.revokeAll()
    }

    func replacePeerEvidence(for session: BAT102AuthorizedSession,
                             with peer: BAT102SyntheticPeer) {
        peerEvidence[ObjectIdentifier(session.connection)] = peer
    }

    func restartService() {
        daemonGeneration += 1
        coordinator.revokeAll()
    }

    func changeHostIdentity() {
        hostID = UUID()
        hostGeneration += 1
        coordinator.revokeAll()
    }

    func advancePowerGeneration() {
        powerGeneration += 1
        coordinator.revokeAll()
    }

    func connect(_ peer: BAT102SyntheticPeer,
                 now: TimeInterval) throws -> BAT102AuthorizedSession {
        guard allowedSigningLabels.contains(peer.signingLabel),
              protocolVersion == 2,
              authorizedUIDs.contains(peer.uid),
              case let .fresh(consoleUID, generation) = consoleObservation,
              consoleUID == peer.uid else {
            throw BAT102FixtureAdmissionError.denied
        }

        let connection = try coordinator.register(scope: .simulation, now: now)
        registeredConnectionCount += 1
        let grant = try coordinator.open(connection, now: now)
        peerEvidence[ObjectIdentifier(connection)] = peer
        let binding = BAT102SessionBinding(
            hostID: hostID,
            hostGeneration: hostGeneration,
            daemonGeneration: daemonGeneration,
            authorizationEpoch: authorizationEpoch,
            powerGeneration: powerGeneration,
            consoleUID: consoleUID,
            consoleGeneration: generation,
            protocolVersion: protocolVersion
        )
        return BAT102AuthorizedSession(peer: peer, connection: connection,
                                        grant: grant, binding: binding)
    }

    private func isCurrent(_ session: BAT102AuthorizedSession) -> Bool {
        guard peerEvidence[ObjectIdentifier(session.connection)] == session.peer,
              allowedSigningLabels.contains(session.peer.signingLabel),
              authorizedUIDs.contains(session.peer.uid),
              hostID == session.binding.hostID,
              hostGeneration == session.binding.hostGeneration,
              daemonGeneration == session.binding.daemonGeneration,
              authorizationEpoch == session.binding.authorizationEpoch,
              powerGeneration == session.binding.powerGeneration,
              protocolVersion == session.binding.protocolVersion,
              case let .fresh(consoleUID, generation) = consoleObservation,
              consoleUID == session.peer.uid,
              consoleUID == session.binding.consoleUID,
              generation == session.binding.consoleGeneration else {
            return false
        }
        return true
    }

    func prepare(_ session: BAT102AuthorizedSession,
                 requestID: UUID = UUID(),
                 now: TimeInterval) throws -> OfflineWriterToken {
        guard isCurrent(session) else {
            // A stale background peer may close only its own connection.
            // It must not revoke a newer primary-console user's session.
            coordinator.close(session.connection)
            throw BAT102FixtureAdmissionError.denied
        }
        let request = try OfflineIPCRequest(
            requestID: requestID,
            sessionID: session.grant.sessionID,
            nonce: session.grant.nonce,
            sequence: session.grant.nextSequence,
            command: .mockOperation(.hysteresis)
        )
        return try coordinator.prepare(OfflineIPCCodec.encodeRequest(request),
                                       on: session.connection, now: now)
    }

    func dispatch(_ token: OfflineWriterToken,
                  for session: BAT102AuthorizedSession,
                  now: TimeInterval) throws {
        guard isCurrent(session) else {
            // A stale background peer may close only its own connection.
            // It must not revoke a newer primary-console user's session.
            coordinator.close(session.connection)
            throw BAT102FixtureAdmissionError.denied
        }
        try coordinator.dispatch(token, now: now)
    }
}

final class BAT102SessionGenerationRecoveryTests: XCTestCase {
    private let allowedPeer = BAT102SyntheticPeer(
        uid: 501, pid: 1001, auditSessionID: 7001,
        signingLabel: "chargeguard.fixture.allowed"
    )

    private func memoryCoordinator() throws -> OfflineSingleWriterCoordinator {
        try OfflineSingleWriterCoordinator(simulationAllowed: true)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory,
            withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func durableCoordinator(_ directory: URL, id: UUID,
                                    mode: OfflineStoreMode,
                                    faultAt: OfflineWriterPhase? = nil) throws
        -> OfflineSingleWriterCoordinator {
        try OfflineSingleWriterCoordinator(simulationAllowed: true,
            directory: directory, expectedStoreID: id, mode: mode, faultAt: faultAt)
    }

    private func durableInput(_ coordinator: OfflineSingleWriterCoordinator,
                              requestID: UUID, now: TimeInterval)
        throws -> (OfflineFixtureConnection, Data) {
        let handle = try coordinator.register(scope: .simulation, now: now)
        let grant = try coordinator.open(handle, now: now)
        let request = try OfflineIPCRequest(requestID: requestID,
            sessionID: grant.sessionID, nonce: grant.nonce,
            sequence: grant.nextSequence, command: .mockOperation(.hysteresis))
        return (handle, try OfflineIPCCodec.encodeRequest(request))
    }

    func testUserAuthorizationDefaultsToDenyWithoutOpeningSession() throws {
        let coordinator = try memoryCoordinator()
        let fixture = BAT102GenerationFixture(coordinator: coordinator)

        XCTAssertThrowsError(try fixture.connect(allowedPeer, now: 0)) {
            XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
        }
        XCTAssertEqual(fixture.registeredConnectionCount, 0)
        XCTAssertEqual(fixture.registeredConnectionCount, 0)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
        XCTAssertFalse(coordinator.diagnostics().executionAuthorized)
        XCTAssertFalse(coordinator.diagnostics().productionAvailable)
    }

    func testConsoleObservationMustBeFreshAndMatchPeerUID() throws {
        let invalid: [BAT102ConsoleObservation] = [
            .stale(uid: 501, generation: 1),
            .none(generation: 1),
            .unknown(generation: 1),
            .fresh(uid: 502, generation: 1)
        ]

        for observation in invalid {
            let coordinator = try memoryCoordinator()
            let fixture = BAT102GenerationFixture(coordinator: coordinator)
            fixture.setAuthorization(true, for: allowedPeer.uid)
            fixture.setConsoleObservation(observation)

            XCTAssertThrowsError(try fixture.connect(allowedPeer, now: 0)) {
                XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
            }
            XCTAssertEqual(fixture.registeredConnectionCount, 0)
            XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
        }
    }

    func testPeerSigningLabelAndProtocolVersionMustBeAllowlisted() throws {
        let coordinator = try memoryCoordinator()
        let fixture = BAT102GenerationFixture(coordinator: coordinator)
        fixture.setAuthorization(true, for: allowedPeer.uid)
        let untrusted = BAT102SyntheticPeer(uid: 501, pid: 1001,
            auditSessionID: 7001, signingLabel: "untrusted.fixture")
        XCTAssertThrowsError(try fixture.connect(untrusted, now: 0)) {
            XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
        }
        XCTAssertEqual(fixture.registeredConnectionCount, 0)

        fixture.setProtocolVersion(1)
        XCTAssertThrowsError(try fixture.connect(allowedPeer, now: 1)) {
            XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
        }
        XCTAssertEqual(fixture.registeredConnectionCount, 0)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
    }

    func testSessionBindingRejectsChangedPIDAndAuditSessionEvidence() throws {
        let replacements = [
            BAT102SyntheticPeer(uid: 501, pid: 2002, auditSessionID: 7001,
                                signingLabel: "chargeguard.fixture.allowed"),
            BAT102SyntheticPeer(uid: 501, pid: 1001, auditSessionID: 7002,
                                signingLabel: "chargeguard.fixture.allowed")
        ]

        for replacement in replacements {
            let coordinator = try memoryCoordinator()
            let fixture = BAT102GenerationFixture(coordinator: coordinator)
            fixture.setAuthorization(true, for: allowedPeer.uid)
            let session = try fixture.connect(allowedPeer, now: 0)
            fixture.replacePeerEvidence(for: session, with: replacement)

            XCTAssertThrowsError(try fixture.prepare(session, now: 1)) {
                XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
            }
            XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
            XCTAssertFalse(coordinator.diagnostics().writerHeld)
        }
    }

    func testAuthorizationEpochRevokesPreparedSessionAndRequiresFreshHandshake() throws {
        let coordinator = try memoryCoordinator()
        let fixture = BAT102GenerationFixture(coordinator: coordinator)
        fixture.setAuthorization(true, for: allowedPeer.uid)
        let oldSession = try fixture.connect(allowedPeer, now: 0)
        let oldToken = try fixture.prepare(oldSession, now: 1)

        fixture.setAuthorization(false, for: allowedPeer.uid)
        XCTAssertThrowsError(try fixture.dispatch(oldToken, for: oldSession, now: 2)) {
            XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
        }
        XCTAssertEqual(coordinator.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertFalse(coordinator.diagnostics().writerHeld)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)

        XCTAssertThrowsError(try fixture.prepare(oldSession, now: 3)) {
            XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
        }
        fixture.setAuthorization(true, for: allowedPeer.uid)
        let newSession = try fixture.connect(allowedPeer, now: 4)
        XCTAssertNotEqual(newSession.grant.sessionID, oldSession.grant.sessionID)
        XCTAssertNotEqual(newSession.grant.nonce, oldSession.grant.nonce)
        XCTAssertEqual(newSession.binding.authorizationEpoch, fixture.authorizationEpoch)
        _ = try fixture.prepare(newSession, now: 5)
        XCTAssertEqual(coordinator.diagnostics().phase, .prepared)
    }

    func testDaemonHostAndPowerGenerationChangesAbortBeforeDispatch() throws {
        let coordinator = try memoryCoordinator()
        let fixture = BAT102GenerationFixture(coordinator: coordinator)
        fixture.setAuthorization(true, for: allowedPeer.uid)

        let daemonSession = try fixture.connect(allowedPeer, now: 0)
        let daemonToken = try fixture.prepare(daemonSession, now: 1)
        fixture.restartService()
        XCTAssertThrowsError(try fixture.dispatch(daemonToken, for: daemonSession, now: 2)) {
            XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
        }
        XCTAssertEqual(coordinator.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
        XCTAssertFalse(coordinator.diagnostics().writerHeld)

        let hostSession = try fixture.connect(allowedPeer, now: 3)
        let hostToken = try fixture.prepare(hostSession, now: 4)
        fixture.changeHostIdentity()
        XCTAssertThrowsError(try fixture.dispatch(hostToken, for: hostSession, now: 5)) {
            XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
        }
        XCTAssertEqual(coordinator.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
        XCTAssertFalse(coordinator.diagnostics().writerHeld)

        let powerSession = try fixture.connect(allowedPeer, now: 6)
        let powerToken = try fixture.prepare(powerSession, now: 7)
        fixture.advancePowerGeneration()
        XCTAssertThrowsError(try fixture.dispatch(powerToken, for: powerSession, now: 8)) {
            XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
        }
        XCTAssertEqual(coordinator.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
        XCTAssertFalse(coordinator.diagnostics().writerHeld)
    }

    func testGenerationRevocationAfterDispatchRemainsReviewRequired() throws {
        let coordinator = try memoryCoordinator()
        let fixture = BAT102GenerationFixture(coordinator: coordinator)
        fixture.setAuthorization(true, for: allowedPeer.uid)
        let session = try fixture.connect(allowedPeer, now: 0)
        let token = try fixture.prepare(session, now: 1)
        try fixture.dispatch(token, for: session, now: 2)

        fixture.restartService()
        XCTAssertEqual(coordinator.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(coordinator.diagnostics().writerHeld)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 1)

        let replacementSession = try fixture.connect(allowedPeer, now: 3)
        XCTAssertThrowsError(try fixture.prepare(replacementSession, now: 4)) {
            XCTAssertEqual($0 as? OfflineWriterError, .reviewRequired)
        }
        try coordinator.acknowledge(token, succeeded: true, now: 5)
        XCTAssertNil(try coordinator.confirm(token, matches: true, now: 5))
        XCTAssertEqual(coordinator.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(coordinator.diagnostics().writerHeld)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 1)
    }

    func testPreparedCheckpointRestartBecomesAbortedWithoutHandoff() throws {
        let directory = try temporaryDirectory()
        let storeID = UUID()
        let requestID = UUID()
        do {
            let coordinator = try durableCoordinator(directory, id: storeID, mode: .provisionNew)
            let (handle, data) = try durableInput(coordinator, requestID: requestID, now: 0)
            _ = try coordinator.prepare(data, on: handle, now: 1)
            XCTAssertEqual(coordinator.diagnostics().phase, .prepared)
            XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
        }

        let file = directory.appendingPathComponent(OfflineTransactionStore.filename)
        let coordinator = try durableCoordinator(directory, id: storeID, mode: .reopenExisting)
        XCTAssertEqual(coordinator.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertFalse(coordinator.diagnostics().writerHeld)
        XCTAssertEqual(coordinator.diagnostics().admittedCount, 1)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
        let checkpoint = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(checkpoint.contains("\"phase\":\"abortedBeforeDispatch\""))

        let (replayHandle, replayData) = try durableInput(coordinator,
            requestID: requestID, now: 1)
        XCTAssertThrowsError(try coordinator.prepare(replayData, on: replayHandle, now: 1)) {
            XCTAssertEqual($0 as? OfflineWriterError, .replay)
        }

        let (freshHandle, freshData) = try durableInput(coordinator,
            requestID: UUID(), now: 2)
        _ = try coordinator.prepare(freshData, on: freshHandle, now: 2)
        XCTAssertEqual(coordinator.diagnostics().phase, .prepared)
        XCTAssertEqual(coordinator.diagnostics().admittedCount, 2)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
    }

    func testDispatchedAndAcknowledgedRestartRemainQuarantined() throws {
        for cut in [OfflineWriterPhase.dispatched, .acknowledged] {
            let directory = try temporaryDirectory()
            let storeID = UUID()
            do {
                let coordinator = try durableCoordinator(directory, id: storeID, mode: .provisionNew)
                let (handle, data) = try durableInput(coordinator, requestID: UUID(), now: 0)
                let token = try coordinator.prepare(data, on: handle, now: 1)
                try coordinator.dispatch(token, now: 2)
                if cut == .acknowledged {
                    try coordinator.acknowledge(token, succeeded: true, now: 3)
                }
                XCTAssertEqual(coordinator.diagnostics().phase, cut)
            }

            let file = directory.appendingPathComponent(OfflineTransactionStore.filename)
            let bytes = try Data(contentsOf: file)
            let coordinator = try durableCoordinator(directory, id: storeID, mode: .reopenExisting)
            XCTAssertEqual(coordinator.diagnostics().phase, .reviewRequired)
            XCTAssertTrue(coordinator.diagnostics().writerHeld)
            XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)

            let (handle, data) = try durableInput(coordinator, requestID: UUID(), now: 1)
            XCTAssertThrowsError(try coordinator.prepare(data, on: handle, now: 1)) {
                XCTAssertEqual($0 as? OfflineWriterError, .reviewRequired)
            }
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
        }
    }

    func testUncertainPreparedRecoveryWriteFailsClosed() throws {
        let directory = try temporaryDirectory()
        let storeID = UUID()
        do {
            let coordinator = try durableCoordinator(directory, id: storeID, mode: .provisionNew)
            let (handle, data) = try durableInput(coordinator, requestID: UUID(), now: 0)
            _ = try coordinator.prepare(data, on: handle, now: 1)
        }

        let coordinator = try durableCoordinator(directory, id: storeID,
            mode: .reopenExisting, faultAt: .abortedBeforeDispatch)
        XCTAssertTrue(coordinator.diagnostics().storageFaultLatched)
        XCTAssertEqual(coordinator.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(coordinator.diagnostics().writerHeld)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)
        XCTAssertThrowsError(try coordinator.register(scope: .simulation, now: 2)) {
            XCTAssertEqual($0 as? OfflineWriterError, .storageFailure)
        }
    }

    func testStaleBackgroundSessionCannotRevokeCurrentConsoleSession() throws {
        let coordinator = try memoryCoordinator()
        let fixture = BAT102GenerationFixture(coordinator: coordinator)
        let peerB = BAT102SyntheticPeer(uid: 502, pid: 2002, auditSessionID: 7002,
                                        signingLabel: "chargeguard.fixture.allowed")
        fixture.setAuthorization(true, for: allowedPeer.uid)
        let sessionA = try fixture.connect(allowedPeer, now: 0)

        fixture.setAuthorization(true, for: peerB.uid)
        fixture.setConsoleObservation(.fresh(uid: peerB.uid, generation: 2))
        let sessionB = try fixture.connect(peerB, now: 2)

        // A's background process is still present, but its old session is stale.
        // Rejecting A must close only A's handle, not revoke B's fresh session.
        XCTAssertThrowsError(try fixture.prepare(sessionA, now: 3)) {
            XCTAssertEqual($0 as? BAT102FixtureAdmissionError, .denied)
        }
        let tokenB = try fixture.prepare(sessionB, now: 4)
        try fixture.dispatch(tokenB, for: sessionB, now: 5)
        try coordinator.acknowledge(tokenB, succeeded: true, now: 6)
        let reply = try coordinator.confirm(tokenB, matches: true, now: 6)

        XCTAssertEqual(reply?.result, .mockCompleted)
        XCTAssertEqual(coordinator.diagnostics().phase, .verified)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 1)
        XCTAssertFalse(coordinator.diagnostics().writerHeld)
    }

    func testClosingBackgroundConnectionDoesNotAbortPrimaryUsersOperation() throws {
        let coordinator = try memoryCoordinator()
        let fixture = BAT102GenerationFixture(coordinator: coordinator)
        let peerB = BAT102SyntheticPeer(uid: 502, pid: 2002, auditSessionID: 7002,
                                        signingLabel: "chargeguard.fixture.allowed")
        fixture.setAuthorization(true, for: allowedPeer.uid)
        let sessionA = try fixture.connect(allowedPeer, now: 0)

        fixture.setAuthorization(true, for: peerB.uid)
        fixture.setConsoleObservation(.fresh(uid: peerB.uid, generation: 2))
        let sessionB = try fixture.connect(peerB, now: 2)
        let tokenB = try fixture.prepare(sessionB, now: 3)

        // A precise logout event for the old background connection is local.
        coordinator.close(sessionA.connection)
        XCTAssertEqual(coordinator.diagnostics().phase, .prepared)
        XCTAssertTrue(coordinator.diagnostics().writerHeld)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 0)

        try fixture.dispatch(tokenB, for: sessionB, now: 4)
        try coordinator.acknowledge(tokenB, succeeded: true, now: 5)
        let reply = try coordinator.confirm(tokenB, matches: true, now: 5)
        XCTAssertEqual(reply?.result, .mockCompleted)
        XCTAssertEqual(coordinator.diagnostics().phase, .verified)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 1)
    }

    func testCrossUserNonceSessionAndRequestIDReplayAreRejected() throws {
        let coordinator = try memoryCoordinator()
        let fixture = BAT102GenerationFixture(coordinator: coordinator)
        let peerB = BAT102SyntheticPeer(uid: 502, pid: 2002, auditSessionID: 7002,
                                        signingLabel: "chargeguard.fixture.allowed")
        fixture.setAuthorization(true, for: allowedPeer.uid)
        let sessionA = try fixture.connect(allowedPeer, now: 0)
        let requestID = UUID()
        _ = try fixture.prepare(sessionA, requestID: requestID, now: 1)

        fixture.setAuthorization(true, for: peerB.uid)
        fixture.setConsoleObservation(.fresh(uid: peerB.uid, generation: 2))
        let firstBSession = try fixture.connect(peerB, now: 2)

        // User B cannot present User A's session identity or nonce on B's connection.
        let borrowed = try OfflineIPCRequest(
            requestID: UUID(),
            sessionID: sessionA.grant.sessionID,
            nonce: sessionA.grant.nonce,
            sequence: sessionA.grant.nextSequence,
            command: .mockOperation(.hysteresis)
        )
        XCTAssertThrowsError(try coordinator.prepare(
            OfflineIPCCodec.encodeRequest(borrowed), on: firstBSession.connection, now: 3
        ))

        // A wrong-session attempt invalidates that connection; B must handshake again.
        let freshBSession = try fixture.connect(peerB, now: 4)
        XCTAssertNotEqual(freshBSession.grant.sessionID, sessionA.grant.sessionID)
        XCTAssertNotEqual(freshBSession.grant.nonce, sessionA.grant.nonce)

        // The host-wide request ledger still consumes A's admitted request ID.
        XCTAssertThrowsError(try fixture.prepare(freshBSession, requestID: requestID, now: 5)) {
            XCTAssertEqual($0 as? OfflineWriterError, .replay)
        }
        let freshToken = try fixture.prepare(freshBSession, now: 6)
        try fixture.dispatch(freshToken, for: freshBSession, now: 7)
        try coordinator.acknowledge(freshToken, succeeded: true, now: 8)
        let reply = try coordinator.confirm(freshToken, matches: true, now: 8)

        XCTAssertEqual(reply?.result, .mockCompleted)
        XCTAssertEqual(coordinator.diagnostics().phase, .verified)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 1)
    }

}
#endif

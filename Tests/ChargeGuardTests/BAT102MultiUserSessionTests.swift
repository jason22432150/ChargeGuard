import Foundation
import XCTest
import ChargeGuardIPC
@testable import ChargeGuardHelperCore

#if os(macOS)
// Synthetic same-process fixture only; no OS authentication or hardware access.
private final class BAT102FixtureHarness {
    struct UserSession {
        let uid: UInt32
        let connection: OfflineFixtureConnection
        let grant: OfflineSessionGrant
        let consoleGeneration: UInt64
    }
    let coordinator: OfflineSingleWriterCoordinator
    private(set) var consoleUID: UInt32?
    private(set) var consoleGeneration: UInt64 = 1
    private(set) var machineTarget = 60
    private(set) var uiPreferences: [UInt32: String] = [:]
    var simulated: Bool { true }
    var productionPeerAuthenticated: Bool { false }
    var hardwareExecutionAuthorized: Bool { false }

    init() throws { coordinator = try OfflineSingleWriterCoordinator(simulationAllowed: true) }
    func connect(uid: UInt32, now: TimeInterval) throws -> UserSession {
        let connection = try coordinator.register(scope: .simulation, now: now)
        let grant = try coordinator.open(connection, now: now)
        return UserSession(uid: uid, connection: connection, grant: grant,
                           consoleGeneration: consoleGeneration)
    }
    func setConsoleUser(_ uid: UInt32?, now: TimeInterval) {
        consoleUID = uid
        consoleGeneration += 1
        coordinator.revokeAll()
    }
    func setPreference(_ value: String, for uid: UInt32) { uiPreferences[uid] = value }
    func preference(for uid: UInt32) -> String? { uiPreferences[uid] }
    func readMachineTarget(for _: UserSession) -> Int { machineTarget }
    func prepare(_ session: UserSession, requestID: UUID = UUID(),
                 now: TimeInterval) throws -> OfflineWriterToken {
        let request = try OfflineIPCRequest(requestID: requestID,
            sessionID: session.grant.sessionID, nonce: session.grant.nonce,
            sequence: 1, command: .mockOperation(.hysteresis))
        return try coordinator.prepare(OfflineIPCCodec.encodeRequest(request),
                                       on: session.connection, now: now)
    }
    @discardableResult
    func complete(_ token: OfflineWriterToken, target: Int, now: TimeInterval) throws -> Bool {
        try coordinator.dispatch(token, now: now)
        try coordinator.acknowledge(token, succeeded: true, now: now)
        guard let reply = try coordinator.confirm(token, matches: true, now: now),
              reply.result == .mockCompleted else { return false }
        machineTarget = target
        return true
    }
}

final class BAT102MultiUserSessionTests: XCTestCase {
    func testMachineWideTargetIsSharedWhileUIPreferencesArePerUser() throws {
        let fixture = try BAT102FixtureHarness()
        let userA = try fixture.connect(uid: 501, now: 0)
        XCTAssertTrue(try fixture.complete(fixture.prepare(userA, now: 1), target: 80, now: 1))
        let userB = try fixture.connect(uid: 502, now: 2)
        XCTAssertEqual(fixture.readMachineTarget(for: userA), 80)
        XCTAssertEqual(fixture.readMachineTarget(for: userB), 80)
        fixture.setPreference("dark", for: userA.uid)
        fixture.setPreference("light", for: userB.uid)
        XCTAssertEqual(fixture.preference(for: userA.uid), "dark")
        XCTAssertEqual(fixture.preference(for: userB.uid), "light")
        XCTAssertTrue(fixture.simulated)
        XCTAssertFalse(fixture.productionPeerAuthenticated)
        XCTAssertFalse(fixture.hardwareExecutionAuthorized)
    }

    func testFastUserSwitchRevokesOldSessionAndRequiresFreshHandshake() throws {
        let fixture = try BAT102FixtureHarness()
        let userA = try fixture.connect(uid: 501, now: 0)
        fixture.setConsoleUser(502, now: 1)
        XCTAssertThrowsError(try fixture.prepare(userA, now: 2))
        let userB = try fixture.connect(uid: 502, now: 2)
        XCTAssertNotEqual(userB.grant.sessionID, userA.grant.sessionID)
        XCTAssertNotEqual(userB.grant.nonce, userA.grant.nonce)
        XCTAssertEqual(userB.consoleGeneration, fixture.consoleGeneration)
        XCTAssertEqual(fixture.coordinator.diagnostics().mockDispatchCount, 0)
    }

    func testSwitchBeforeDispatchAbortsWithoutMockHandoff() throws {
        let fixture = try BAT102FixtureHarness()
        let userA = try fixture.connect(uid: 501, now: 0)
        let token = try fixture.prepare(userA, now: 1)
        fixture.setConsoleUser(502, now: 2)
        XCTAssertEqual(fixture.coordinator.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertEqual(fixture.coordinator.diagnostics().mockDispatchCount, 0)
        XCTAssertFalse(fixture.coordinator.diagnostics().writerHeld)
        XCTAssertThrowsError(try fixture.coordinator.dispatch(token, now: 3))
        XCTAssertEqual(fixture.coordinator.diagnostics().mockDispatchCount, 0)
    }

    func testSwitchAfterDispatchRequiresReviewAndLateEvidenceCannotUnlock() throws {
        let fixture = try BAT102FixtureHarness()
        let userA = try fixture.connect(uid: 501, now: 0)
        let token = try fixture.prepare(userA, now: 1)
        try fixture.coordinator.dispatch(token, now: 1)
        fixture.setConsoleUser(502, now: 2)
        XCTAssertEqual(fixture.coordinator.diagnostics().phase, .reviewRequired)
        try fixture.coordinator.acknowledge(token, succeeded: true, now: 3)
        XCTAssertNil(try fixture.coordinator.confirm(token, matches: true, now: 3))
        let userB = try fixture.connect(uid: 502, now: 4)
        XCTAssertThrowsError(try fixture.prepare(userB, now: 4))
        XCTAssertEqual(fixture.coordinator.diagnostics().phase, .reviewRequired)
        XCTAssertEqual(fixture.coordinator.diagnostics().mockDispatchCount, 1)
        XCTAssertTrue(fixture.coordinator.diagnostics().writerHeld)
        XCTAssertEqual(fixture.machineTarget, 60)
    }

    func testSleepWakeInvalidatesSessionsWithoutRestoringMachineTarget() throws {
        let fixture = try BAT102FixtureHarness()
        let userA = try fixture.connect(uid: 501, now: 0)
        XCTAssertTrue(try fixture.complete(fixture.prepare(userA, now: 1), target: 80, now: 1))
        fixture.setConsoleUser(nil, now: 2)
        XCTAssertThrowsError(try fixture.prepare(userA, now: 3))
        fixture.setConsoleUser(501, now: 4)
        let afterWake = try fixture.connect(uid: 501, now: 4)
        XCTAssertNotEqual(afterWake.grant.sessionID, userA.grant.sessionID)
        XCTAssertEqual(fixture.readMachineTarget(for: afterWake), 80)
        XCTAssertEqual(fixture.coordinator.diagnostics().mockDispatchCount, 1)
        XCTAssertFalse(fixture.hardwareExecutionAuthorized)
    }

    func testLogoutDoesNotAutomaticallyRestoreVerifiedMachineTarget() throws {
        let fixture = try BAT102FixtureHarness()
        let userA = try fixture.connect(uid: 501, now: 0)
        XCTAssertTrue(try fixture.complete(fixture.prepare(userA, now: 1), target: 85, now: 1))
        fixture.setConsoleUser(nil, now: 2)
        XCTAssertEqual(fixture.machineTarget, 85)
        XCTAssertEqual(fixture.coordinator.diagnostics().phase, .verified)
        XCTAssertEqual(fixture.coordinator.diagnostics().mockDispatchCount, 1)
    }
}
#endif

import Foundation
import XCTest
import ChargeGuardIPC
@testable import ChargeGuardHelperCore

#if os(macOS)
private enum BAT102ExternalChangeError: Error, Equatable {
    case reviewRequired
}

private struct BAT102ExternalChangeSession {
    let connection: OfflineFixtureConnection
    let grant: OfflineSessionGrant
}

private final class BAT102ExternalTargetFixture {
    let coordinator: OfflineSingleWriterCoordinator
    private(set) var verifiedTarget = 60
    private(set) var observedNativeTarget = 60
    private(set) var targetRevision: UInt64 = 1
    private(set) var conflict = false

    init(coordinator: OfflineSingleWriterCoordinator) {
        self.coordinator = coordinator
    }

    var displayedVerifiedTarget: Int? {
        conflict ? nil : verifiedTarget
    }

    func connect(now: TimeInterval) throws -> BAT102ExternalChangeSession {
        let connection = try coordinator.register(scope: .simulation, now: now)
        let grant = try coordinator.open(connection, now: now)
        return BAT102ExternalChangeSession(connection: connection, grant: grant)
    }

    func prepare(_ session: BAT102ExternalChangeSession, target: Int,
                 now: TimeInterval) throws -> OfflineWriterToken {
        guard !conflict, observedNativeTarget == verifiedTarget else {
            throw BAT102ExternalChangeError.reviewRequired
        }
        let request = try OfflineIPCRequest(
            requestID: UUID(),
            sessionID: session.grant.sessionID,
            nonce: session.grant.nonce,
            sequence: session.grant.nextSequence,
            command: .mockOperation(.hysteresis)
        )
        _ = target // The requested target is fixture metadata, not a native command.
        return try coordinator.prepare(OfflineIPCCodec.encodeRequest(request),
                                       on: session.connection, now: now)
    }

    func simulateExpectedNativeApply(to target: Int) {
        observedNativeTarget = target
    }

    func recordExternalNativeChange(to target: Int) {
        observedNativeTarget = target
        if target != verifiedTarget { conflict = true }
    }

    func confirm(_ token: OfflineWriterToken, desiredTarget: Int,
                 now: TimeInterval) throws -> Bool {
        let matches = !conflict && observedNativeTarget == desiredTarget
        let reply = try coordinator.confirm(token, matches: matches, now: now)
        guard reply != nil else {
            conflict = true
            return false
        }
        verifiedTarget = desiredTarget
        observedNativeTarget = desiredTarget
        targetRevision += 1
        conflict = false
        return true
    }
}

final class BAT102ExternalNativeChangeTests: XCTestCase {
    func testExternalNativeChangeBeforeReadbackRequiresReviewWithoutRestore() throws {
        let coordinator = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        let fixture = BAT102ExternalTargetFixture(coordinator: coordinator)
        let session = try fixture.connect(now: 0)
        let token = try fixture.prepare(session, target: 80, now: 1)
        try coordinator.dispatch(token, now: 2)
        try coordinator.acknowledge(token, succeeded: true, now: 3)

        // Simulate another process changing the native value after dispatch.
        fixture.simulateExpectedNativeApply(to: 80)
        fixture.recordExternalNativeChange(to: 90)
        XCTAssertFalse(try fixture.confirm(token, desiredTarget: 80, now: 4))

        XCTAssertEqual(coordinator.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(coordinator.diagnostics().writerHeld)
        XCTAssertEqual(coordinator.diagnostics().mockDispatchCount, 1)
        XCTAssertEqual(fixture.verifiedTarget, 60)
        XCTAssertEqual(fixture.observedNativeTarget, 90)
        XCTAssertEqual(fixture.targetRevision, 1)
        XCTAssertTrue(fixture.conflict)
        XCTAssertNil(fixture.displayedVerifiedTarget)
        // No rollback, retry or restore is issued by the fixture.
    }
}
#endif

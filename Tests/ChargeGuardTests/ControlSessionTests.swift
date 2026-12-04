import Foundation
import XCTest
import ChargeGuardHelperCore
#if os(macOS)
final class ControlSessionTests: XCTestCase {
    let first = PeerIdentity(pid: 101, effectiveUID: 501)
    let second = PeerIdentity(pid: 102, effectiveUID: 502)
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func setup() throws -> ControlSessionCoordinator {
        let c = try ControlSessionCoordinator(directoryURL: fixture(), simulationAllowed: true)
        try c.observeConsole(uid: 501, acquiredAt: 0, now: 0)
        return c
    }
    func testDefaultAndInactiveUserDenied() throws {
        let c = try ControlSessionCoordinator(directoryURL: fixture())
        try c.observeConsole(uid: 501, acquiredAt: 0, now: 0)
        XCTAssertThrowsError(try c.acquire(peer: first, now: 0)) {
            XCTAssertEqual($0 as? OwnershipError, .simulationRequired)
        }
        let mock = try setup()
        XCTAssertThrowsError(try mock.acquire(peer: second, now: 0))
        XCTAssertFalse(mock.snapshot().executionAuthorized)
        XCTAssertFalse(mock.snapshot().replayAllowed)
    }
    func testExclusiveOwnerAndCleanHandover() throws {
        let c = try setup()
        let old = try c.acquire(peer: first, now: 0)
        XCTAssertThrowsError(try c.acquire(peer: first, now: 0))
        XCTAssertThrowsError(try c.acquire(peer: second, now: 0))
        try c.observeConsole(uid: 502, acquiredAt: 1, now: 1)
        XCTAssertEqual(c.snapshot().status, .idle)
        let new = try c.acquire(peer: second, now: 1)
        XCTAssertGreaterThan(new.generation, old.generation)
        XCTAssertNotEqual(new.id, old.id)
        XCTAssertThrowsError(try c.begin(.forceDischarge, session: old, now: 2))
        XCTAssertEqual(try c.disconnected(old, now: 2).status, .owned)
        XCTAssertEqual(try c.release(new, now: 2).status, .idle)
    }
    func testSwitchWithPendingCheckpointBlocksNewOwnerAndOldAck() throws {
        let c = try setup()
        let owner = try c.acquire(peer: first, now: 0)
        let record = try c.begin(.forceDischarge, session: owner, now: 1)
        try c.observeConsole(uid: 502, acquiredAt: 2, now: 2)
        XCTAssertEqual(c.snapshot().status, .reviewRequired)
        XCTAssertTrue(c.snapshot().hasCheckpoint)
        XCTAssertThrowsError(try c.acquire(peer: second, now: 2))
        XCTAssertThrowsError(try c.acknowledge(.init(id: record.id, operation: record.operation, succeeded: true),
                                              session: owner, now: 3))
    }
    func testVerifiedCheckpointStillRequiresReviewOnDisconnect() throws {
        let c = try setup()
        let owner = try c.acquire(peer: first, now: 0)
        let record = try c.begin(.forceDischarge, session: owner, now: 0)
        _ = try c.acknowledge(.init(id: record.id, operation: record.operation, succeeded: true),
                              session: owner, now: 1)
        let verified = try c.verify(.init(id: record.id, operation: record.operation, acquiredAt: 2,
            adapterConnected: true, chargingPermitted: false, forcedDischarge: true), session: owner, now: 2)
        XCTAssertEqual(verified.phase, .verified)
        XCTAssertEqual(try c.disconnected(owner, now: 3).status, .reviewRequired)
        XCTAssertThrowsError(try c.acquire(peer: first, now: 4))
    }
    func testNoConsoleAndExpiryRevoke() throws {
        let c = try setup()
        let owner = try c.acquire(peer: first, now: 0)
        XCTAssertEqual(try c.tick(now: 15).status, .idle)
        XCTAssertThrowsError(try c.acquire(peer: first, now: 15))
        try c.observeConsole(uid: 501, acquiredAt: 16, now: 16)
        let new = try c.acquire(peer: first, now: 16)
        XCTAssertNotEqual(new.id, owner.id)
        try c.observeConsole(uid: nil, acquiredAt: 17, now: 17)
        XCTAssertEqual(c.snapshot().status, .idle)
        XCTAssertThrowsError(try c.acquire(peer: first, now: 17))
    }
    func testInvalidObservationAndClockFailClosed() throws {
        let c = try setup()
        _ = try c.acquire(peer: first, now: 0)
        XCTAssertThrowsError(try c.observeConsole(uid: 501, acquiredAt: 0, now: 1))
        XCTAssertEqual(c.snapshot().status, .reviewRequired)
        let other = try setup()
        XCTAssertThrowsError(try other.tick(now: -1))
        XCTAssertEqual(other.snapshot().reason, .clockFault)
        XCTAssertThrowsError(try other.acquire(peer: first, now: 1))
    }
    func testRestartCannotAcquireWithExistingCheckpoint() throws {
        let root = try fixture()
        let c = try ControlSessionCoordinator(directoryURL: root, simulationAllowed: true)
        try c.observeConsole(uid: 501, acquiredAt: 0, now: 0)
        let owner = try c.acquire(peer: first, now: 0)
        _ = try c.begin(.inhibitCharging, session: owner, now: 0)
        let restarted = try ControlSessionCoordinator(directoryURL: root, simulationAllowed: true)
        try restarted.observeConsole(uid: 501, acquiredAt: 0, now: 0)
        XCTAssertEqual(restarted.snapshot().status, .reviewRequired)
        XCTAssertThrowsError(try restarted.acquire(peer: first, now: 0))
    }
    func testJournalFailureAndServiceLossLatchReview() throws {
        let c = try setup()
        let owner = try c.acquire(peer: first, now: 0)
        let record = try c.begin(.restoreAdapter, session: owner, now: 0)
        let failed = try c.acknowledge(.init(id: record.id, operation: record.operation, succeeded: false),
                                       session: owner, now: 1)
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertEqual(c.snapshot().status, .reviewRequired)
        let other = try setup()
        _ = try other.acquire(peer: first, now: 0)
        XCTAssertEqual(try other.serviceUnavailable(now: 1).status, .reviewRequired)
        try other.observeConsole(uid: 501, acquiredAt: 2, now: 2)
        XCTAssertThrowsError(try other.acquire(peer: first, now: 2))
    }
    func testCheckpointExpiryAndWrongSessionCannotMutate() throws {
        let c = try setup()
        let owner = try c.acquire(peer: first, now: 0)
        let record = try c.begin(.restoreAdapter, session: owner, now: 1)
        XCTAssertEqual(try c.tick(now: 15).status, .reviewRequired)
        XCTAssertThrowsError(try c.acknowledge(.init(id: record.id, operation: record.operation, succeeded: true),
                                              session: owner, now: 15))
    }
}
#endif

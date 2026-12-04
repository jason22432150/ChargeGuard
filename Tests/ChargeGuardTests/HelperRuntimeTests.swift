import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardIPC
import ChargeGuardHelperCore

#if os(macOS)
final class HelperRuntimeTests: XCTestCase {
    let peer = PeerIdentity(pid: 123, effectiveUID: 501)
    let manifest = InstallationManifest(build: 1)
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func service(_ at: Double, stopped: Bool = false,
                 registration: RegistrationStatus = .enabled,
                 installed: InstallationManifest? = InstallationManifest(build: 1)) -> RuntimeServiceObservation {
        .init(acquiredAt: at, registration: registration, installed: installed, stopped: stopped, macOSMajor: 15)
    }
    func setup(_ root: URL, stopped: Bool = false) throws -> HelperRuntimeCoordinator {
        let runtime = try HelperRuntimeCoordinator(directoryURL: root, simulationAllowed: true)
        try runtime.observeConsole(uid: 501, acquiredAt: 0, now: 0)
        try runtime.observeService(service(0, stopped: stopped), now: 0)
        return runtime
    }
    func sample(_ soc: Double, at: Double, power: PowerSource = .adapter,
                source: ReadingSource = .mock) -> SleepSample {
        let settings = PolicySettings(enabled: true, limits: PolicySettings.defaults().limits, aboveLimitMode: .discharge)
        let snapshot = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: at), source: source,
            presence: .present, powerSource: power, chargePercent: soc, isCharging: false, adapterConnection: .connected)
        return .init(input: .init(settings: settings, freshness: .fresh, snapshot: snapshot),
                     generation: 0, acquiredAt: at)
    }
    func confirm(_ runtime: HelperRuntimeCoordinator, _ r: JournalRecord, _ owner: OwnerSession, at: Double) throws {
        _ = try runtime.acknowledge(.init(id: r.id, operation: r.operation, succeeded: true), session: owner, now: at)
    }
    func readback(_ r: JournalRecord, at: Double, forced: Bool = false, charging: Bool = false) -> JournalReadback {
        .init(id: r.id, operation: r.operation, acquiredAt: at, adapterConnected: true,
              chargingPermitted: charging, forcedDischarge: forced)
    }

    func testPolicyToJournalAndRecoveryReadback() throws {
        let root = try fixture()
        let rt = try setup(root)
        let owner = try rt.acquire(peer: peer, now: 0)
        let start = try rt.evaluate(.sample, sample: sample(95, at: 0), session: owner, now: 0)
        let r = try XCTUnwrap(start.prepared)
        XCTAssertEqual(r.operation, .forceDischarge)
        XCTAssertFalse(start.executionAuthorized)
        let checkpoint = try OperationJournal(directoryURL: root).startup()
        XCTAssertEqual(checkpoint.record?.id, r.id)
        XCTAssertEqual(checkpoint.record?.phase, .prepared)
        try confirm(rt, r, owner, at: 1)
        XCTAssertEqual(try rt.verify(readback(r, at: 2, forced: true), session: owner, now: 2).phase, .verified)
        let restore = try rt.evaluate(.sample, sample: sample(80, at: 3, power: .battery), session: owner, now: 3)
        let rr = try XCTUnwrap(restore.prepared)
        XCTAssertEqual(rr.operation, .restoreAdapter)
        XCTAssertNotNil(restore.decision.recoveryAttempt)
        try confirm(rt, rr, owner, at: 4)
        XCTAssertEqual(try rt.verify(readback(rr, at: 5), sample: sample(79, at: 5), session: owner, now: 5).phase, .verified)
        let next = try rt.evaluate(.sample, sample: sample(25, at: 6), session: owner, now: 6)
        XCTAssertEqual(next.prepared?.operation, .allowCharging)
    }

    func testPendingCommandCannotBeSupersededAndRestartIsLocked() throws {
        let root = try fixture()
        let rt = try setup(root)
        let owner = try rt.acquire(peer: peer, now: 0)
        let r = try XCTUnwrap(rt.evaluate(.sample, sample: sample(95, at: 0), session: owner, now: 0).prepared)
        XCTAssertThrowsError(try rt.evaluate(.didSleep, session: owner, now: 1)) {
            XCTAssertEqual($0 as? RuntimeError, .operationOutstanding)
        }
        XCTAssertTrue(rt.snapshot().reviewRequired)
        XCTAssertEqual(rt.snapshot().pendingOperation, r.id)
        let restarted = try setup(root)
        XCTAssertTrue(restarted.snapshot().reviewRequired)
        XCTAssertThrowsError(try restarted.acquire(peer: peer, now: 0))
    }

    func testMaintenanceUsesInternalOwnershipAndBlocksAcquisition() throws {
        let rt = try setup(fixture(), stopped: true)
        let target = InstallationManifest(build: 2)
        let d = try rt.requestMaintenance(.update, target: target, now: 0)
        XCTAssertEqual(d.action, .updateMock)
        XCTAssertThrowsError(try rt.acquire(peer: peer, now: 1)) {
            XCTAssertEqual($0 as? RuntimeError, .maintenanceActive)
        }
        _ = try rt.acknowledgeMaintenance(.init(id: 1, kind: .update, succeeded: true), now: 2)
        let result = try rt.observeService(service(3, stopped: true, installed: target), now: 3)
        XCTAssertEqual(result?.reason, .verified)
        XCTAssertThrowsError(try rt.acquire(peer: peer, now: 3))
        try rt.observeService(service(4, installed: target), now: 4)
        _ = try rt.acquire(peer: peer, now: 4)
        XCTAssertEqual(rt.snapshot().ownership.status, .owned)
        XCTAssertEqual(try rt.requestMaintenance(.remove, target: nil, now: 4).action, .none)
    }

    func testServiceStartsDuringMaintenanceLocksReview() throws {
        let rt = try setup(fixture(), stopped: true)
        _ = try rt.requestMaintenance(.remove, target: nil, now: 0)
        let result = try rt.observeService(service(1), now: 1)
        XCTAssertEqual(result?.reason, .unsafePreflight)
        XCTAssertTrue(rt.snapshot().reviewRequired)
        XCTAssertThrowsError(try rt.acquire(peer: peer, now: 1))
    }

    func testTimeoutWithoutFeedbackPreservesCheckpoint() throws {
        let root = try fixture()
        let rt = try setup(root)
        let owner = try rt.acquire(peer: peer, now: 0)
        let r = try XCTUnwrap(rt.evaluate(.sample, sample: sample(95, at: 0), session: owner, now: 0).prepared)
        XCTAssertThrowsError(try rt.tick(now: 5)) {
            XCTAssertEqual($0 as? RuntimeError, .operationTimeout)
        }
        XCTAssertTrue(rt.snapshot().reviewRequired)
        XCTAssertEqual(try OperationJournal(directoryURL: root).startup().record?.id, r.id)
        XCTAssertThrowsError(try confirm(rt, r, owner, at: 6))
    }

    func testExternalCheckpointDeletionFailsClosedBeforeAck() throws {
        let root = try fixture()
        let rt = try setup(root)
        let owner = try rt.acquire(peer: peer, now: 0)
        let r = try XCTUnwrap(rt.evaluate(.sample, sample: sample(95, at: 0), session: owner, now: 0).prepared)
        try FileManager.default.removeItem(at: root.appendingPathComponent("operation-journal.json"))
        XCTAssertThrowsError(try confirm(rt, r, owner, at: 1))
        XCTAssertTrue(rt.snapshot().reviewRequired)
    }

    func testConsoleChangeAndLateFeedbackCannotContinue() throws {
        let rt = try setup(fixture())
        let owner = try rt.acquire(peer: peer, now: 0)
        let r = try XCTUnwrap(rt.evaluate(.sample, sample: sample(95, at: 0), session: owner, now: 0).prepared)
        try rt.observeConsole(uid: 502, acquiredAt: 1, now: 1)
        XCTAssertTrue(rt.snapshot().reviewRequired)
        XCTAssertThrowsError(try confirm(rt, r, owner, at: 2))
        XCTAssertThrowsError(try rt.acquire(peer: .init(pid: 456, effectiveUID: 502), now: 2))
    }

    func testReadOnlyDefaultAndForeignSource() throws {
        let rt = try HelperRuntimeCoordinator(directoryURL: fixture())
        try rt.observeConsole(uid: 501, acquiredAt: 0, now: 0)
        try rt.observeService(service(0), now: 0)
        XCTAssertThrowsError(try rt.acquire(peer: peer, now: 0))
        let mock = try setup(fixture())
        let owner = try mock.acquire(peer: peer, now: 0)
        XCTAssertThrowsError(try mock.evaluate(.sample, sample: sample(95, at: 0, source: .ioPowerSources),
                                               session: owner, now: 0))
        XCTAssertTrue(mock.snapshot().reviewRequired)
        XCTAssertFalse(mock.snapshot().executionAuthorized)
    }

    func testConcurrentAcquireHasOneWinner() throws {
        let rt = try setup(fixture())
        let peer = self.peer
        final class Count: @unchecked Sendable {
            let lock = NSLock()
            var n = 0
            func increment() { lock.lock(); n += 1; lock.unlock() }
        }
        let count = Count()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            if (try? rt.acquire(peer: peer, now: 0)) != nil { count.increment() }
        }
        XCTAssertEqual(count.n, 1)
        XCTAssertEqual(rt.snapshot().ownership.status, .owned)
    }

    func testMaintenanceEvidenceExpiresBeforeVerification() throws {
        let rt = try setup(fixture(), stopped: true)
        _ = try rt.requestMaintenance(.update, target: .init(build: 2), now: 0)
        _ = try rt.acknowledgeMaintenance(.init(id: 1, kind: .update, succeeded: true), now: 9)
        try rt.tick(now: 15)
        XCTAssertTrue(rt.snapshot().reviewRequired)
        XCTAssertEqual(rt.snapshot().maintenance, .reviewRequired)
        _ = try rt.observeService(service(16, stopped: true, installed: .init(build: 2)), now: 16)
        XCTAssertThrowsError(try rt.acquire(peer: peer, now: 16))
    }

    func testVerifiedMaintenanceRejectsUnexpectedInstalledBuild() throws {
        let rt = try setup(fixture(), stopped: true)
        _ = try rt.requestMaintenance(.update, target: .init(build: 2), now: 0)
        _ = try rt.acknowledgeMaintenance(.init(id: 1, kind: .update, succeeded: true), now: 1)
        _ = try rt.observeService(service(2, stopped: true, installed: .init(build: 2)), now: 2)
        XCTAssertThrowsError(try rt.observeService(service(3), now: 3))
        XCTAssertTrue(rt.snapshot().reviewRequired)
        XCTAssertThrowsError(try rt.acquire(peer: peer, now: 3))
    }

    func testExternalCheckpointBlocksMaintenanceBeforeDispatch() throws {
        let root = try fixture()
        let rt = try setup(root, stopped: true)
        // Deliberately inject an out-of-band writer in a private fixture.
        let other = try OperationJournal(directoryURL: root, simulationAllowed: true)
        _ = try other.begin(.forceDischarge, now: 0)
        XCTAssertThrowsError(try rt.requestMaintenance(.remove, target: nil, now: 1))
        XCTAssertTrue(rt.snapshot().reviewRequired)
        XCTAssertEqual(try OperationJournal(directoryURL: root).startup().record?.phase, .prepared)
    }

    func testExternalCheckpointBlocksAcquisition() throws {
        let root = try fixture()
        let rt = try setup(root)
        let other = try OperationJournal(directoryURL: root, simulationAllowed: true)
        _ = try other.begin(.forceDischarge, now: 0)
        XCTAssertThrowsError(try rt.acquire(peer: peer, now: 1))
        XCTAssertTrue(rt.snapshot().reviewRequired)
    }

    func testWireGateCannotCreateOwnerOrMaintenanceTransaction() throws {
        let rt = try setup(fixture())
        let gate = RequestSecurityGate(service: HelperService(), host: peer, clock: { 0 })
        let id = UUID().uuidString
        for command in ["acquire", "forceDischarge", "begin", "remove", "acknowledge"] {
            let raw = Data(("{\"version\":1,\"requestID\":\"\(id)\",\"command\":\"\(command)\"}").utf8)
            XCTAssertEqual(gate.handle(raw, peer: peer).error, .unknownCommand)
        }
        let request = try IPCRequest(command: .getStatus)
        XCTAssertTrue(gate.handle(try IPCRequestCodec.encode(request), peer: peer).ok)
        XCTAssertEqual(rt.snapshot().ownership.status, .idle)
        XCTAssertEqual(rt.snapshot().maintenance, .idle)
        XCTAssertNil(rt.snapshot().pendingOperation)
    }
}
#endif

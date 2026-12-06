import Foundation
import XCTest
import ChargeGuardIPC
@testable import ChargeGuardHelperCore

#if os(macOS)
final class OfflineRecoveryQueryTests: XCTestCase {
    private func fixture() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func coordinator(_ dir: URL, owner: OfflineFixtureRecoveryOwner,
                             mode: OfflineStoreMode, faultAt: OfflineWriterPhase? = nil) throws
        -> OfflineSingleWriterCoordinator {
        try OfflineSingleWriterCoordinator(simulationAllowed: true, directory: dir,
            expectedStoreID: owner.storeID, mode: mode, faultAt: faultAt, recoveryOwner: owner)
    }

    private func connection(_ c: OfflineSingleWriterCoordinator, now: TimeInterval) throws
        -> (OfflineFixtureConnection, OfflineSessionGrant) {
        let h = try c.register(scope: .simulation, now: now)
        return (h, try c.open(h, now: now))
    }

    private func recovery(_ c: OfflineSingleWriterCoordinator, owner: OfflineFixtureRecoveryOwner,
                          now: TimeInterval) throws -> (OfflineFixtureConnection, OfflineSessionGrant) {
        let h = try c.registerRecovery(owner: owner, now: now)
        return (h, try c.openRecovery(h, now: now))
    }

    private func request(_ g: OfflineSessionGrant, command: OfflineIPCCommand,
                         id: UUID = UUID(), sequence: UInt64 = 1, nonce: String? = nil) throws -> Data {
        try OfflineIPCCodec.encodeRequest(OfflineIPCRequest(requestID: id, sessionID: g.sessionID,
            nonce: nonce ?? g.nonce, sequence: sequence, command: command))
    }

    private func expect(_ error: OfflineSessionError, _ action: () throws -> Void,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) {
            XCTAssertEqual($0 as? OfflineSessionError, error, file: file, line: line)
        }
    }

    func testRecoveryOwnerCapabilityAndScopeCannotBeForged() throws {
        let dir = try fixture(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
        let c = try coordinator(dir, owner: owner, mode: .provisionNew)
        let wrong = OfflineFixtureRecoveryOwner(storeID: owner.storeID)
        expect(.denied) { _ = try c.registerRecovery(owner: wrong, now: 0) }
        expect(.denied) { _ = try c.register(scope: .recoveryOnly, now: 0) }
        let (h, g) = try connection(c, now: 0)
        expect(.denied) { _ = try c.openRecovery(h, now: 0) }
        expect(.denied) {
            _ = try c.recoveryQuery(request(g, command: .recoveryLookup(UUID())), on: h, now: 0)
        }
        let (q, qg) = try recovery(c, owner: owner, now: 1)
        expect(.denied) {
            _ = try c.prepare(request(qg, command: .mockOperation(.hysteresis)), on: q, now: 1)
        }
        expect(.denied) {
            _ = try c.recoveryQuery(request(qg, command: .syntheticStatus), on: q, now: 1)
        }
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
        XCTAssertEqual(c.diagnostics().admittedCount, 0)
        XCTAssertEqual(try c.recoveryQuery(request(qg, command: .recoveryLookup(UUID())),
            on: q, now: 1).result, .unavailable)
    }

    func testNoConfiguredOwnerCannotOpenRecovery() throws {
        let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        expect(.denied) {
            _ = try c.registerRecovery(owner: OfflineFixtureRecoveryOwner(storeID: UUID()), now: 0)
        }
        let dir = try fixture(), id = UUID()
        expect(.denied) {
            _ = try OfflineSingleWriterCoordinator(simulationAllowed: true, directory: dir,
                expectedStoreID: id, mode: .provisionNew,
                recoveryOwner: OfflineFixtureRecoveryOwner(storeID: UUID()))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath:
            dir.appendingPathComponent(OfflineTransactionStore.filename).path))
    }

    func testTerminalHistoryAndLostReplyAcrossFreshSessions() throws {
        for completed in [true, false] {
            let dir = try fixture(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
            let operationID = UUID()
            let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
            do {
                let c = try coordinator(dir, owner: owner, mode: .provisionNew)
                let (h, g) = try connection(c, now: 0)
                let token = try c.prepare(request(g, command: .mockOperation(.hysteresis),
                    id: operationID), on: h, now: 1)
                if completed {
                    try c.dispatch(token, now: 1)
                    try c.acknowledge(token, succeeded: true, now: 1)
                    _ = try c.confirm(token, matches: true, now: 1)
                } else { c.revokeAll() }
            }
            let bytes = try Data(contentsOf: file)
            let c = try coordinator(dir, owner: owner, mode: .reopenExisting)
            let (q, g) = try recovery(c, owner: owner, now: 0)
            let data = try request(g, command: .recoveryLookup(operationID))
            let reply = try c.recoveryQuery(data, on: q, now: 1)
            XCTAssertEqual(reply.result, .syntheticHistory)
            let encoded = try OfflineIPCCodec.encodeReply(reply)
            let decoded = try OfflineIPCCodec.decodeRequest(data)
            XCTAssertEqual(try OfflineIPCCodec.decodeReply(encoded, for: decoded), reply)
            let wire = String(decoding: encoded, as: UTF8.self).lowercased()
            XCTAssertFalse(wire.contains(operationID.uuidString.lowercased()))
            XCTAssertFalse(wire.contains("nonce"))
            XCTAssertFalse(wire.contains("snapshot"))
            XCTAssertFalse(reply.executionAuthorized)
            expect(.replay) { _ = try c.recoveryQuery(data, on: q, now: 1) }
            c.close(q)
            let (next, ng) = try recovery(c, owner: owner, now: 2)
            XCTAssertEqual(try c.recoveryQuery(request(ng, command: .recoveryLookup(operationID)),
                on: next, now: 2).result, .syntheticHistory)
            XCTAssertEqual(try c.recoveryQuery(request(ng, command: .recoveryLookup(UUID()), sequence: 2),
                on: next, now: 2).result, .unavailable)
            XCTAssertEqual(c.diagnostics().admittedCount, 1)
            XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            XCTAssertFalse(c.diagnostics().writerHeld)
        }
    }

    func testRecoveredUnresolvedHistoryCannotUnlockOrReplay() throws {
        let dir = try fixture(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
        let operationID = UUID()
        do {
            let c = try coordinator(dir, owner: owner, mode: .provisionNew)
            let (h, g) = try connection(c, now: 0)
            let token = try c.prepare(request(g, command: .mockOperation(.hysteresis),
                id: operationID), on: h, now: 1)
            try c.dispatch(token, now: 1)
        }
        let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
        let bytes = try Data(contentsOf: file)
        let c = try coordinator(dir, owner: owner, mode: .reopenExisting)
        let (q, g) = try recovery(c, owner: owner, now: 0)
        XCTAssertEqual(try c.recoveryQuery(request(g, command: .recoveryLookup(operationID)),
            on: q, now: 1).result, .reviewRequired)
        let (h, hg) = try connection(c, now: 2)
        XCTAssertThrowsError(try c.prepare(request(hg, command: .mockOperation(.hysteresis)),
            on: h, now: 2)) { XCTAssertEqual($0 as? OfflineWriterError, .reviewRequired) }
        XCTAssertTrue(c.diagnostics().writerHeld)
        XCTAssertEqual(c.diagnostics().phase, .reviewRequired)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testQueryDuringActiveExpiryNeverPersistsOrDispatches() throws {
        let dir = try fixture(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
        let c = try coordinator(dir, owner: owner, mode: .provisionNew)
        let operationID = UUID()
        let (h, hg) = try connection(c, now: 0)
        let token = try c.prepare(request(hg, command: .mockOperation(.hysteresis),
            id: operationID), on: h, now: 1)
        let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
        let bytes = try Data(contentsOf: file)
        let (q, g) = try recovery(c, owner: owner, now: 60)
        XCTAssertEqual(try c.recoveryQuery(request(g, command: .recoveryLookup(operationID)),
            on: q, now: 61).result, .reviewRequired)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
        XCTAssertThrowsError(try c.dispatch(token, now: 61)) {
            XCTAssertEqual($0 as? OfflineWriterError, .staleOperation)
        }
        XCTAssertEqual(c.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
    }

    func testChangedCheckpointReturnsUnavailableAndLatchesOwnerWithoutWriting() throws {
        let dir = try fixture(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
        let c = try coordinator(dir, owner: owner, mode: .provisionNew)
        let operationID = UUID()
        let (h, g) = try connection(c, now: 0)
        let token = try c.prepare(request(g, command: .mockOperation(.hysteresis),
            id: operationID), on: h, now: 1)
        try c.dispatch(token, now: 1)
        try c.acknowledge(token, succeeded: true, now: 1)
        _ = try c.confirm(token, matches: true, now: 1)
        let (q, qg) = try recovery(c, owner: owner, now: 2)
        let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
        let altered = Data("{}".utf8)
        try altered.write(to: file)
        XCTAssertEqual(try c.recoveryQuery(request(qg, command: .recoveryLookup(operationID)),
            on: q, now: 2).result, .unavailable)
        XCTAssertTrue(c.diagnostics().storageFaultLatched)
        let (fresh, fg) = try recovery(c, owner: owner, now: 3)
        XCTAssertEqual(try c.recoveryQuery(request(fg, command: .recoveryLookup(operationID)),
            on: fresh, now: 3).result, .unavailable)
        XCTAssertEqual(try Data(contentsOf: file), altered)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 1)
        XCTAssertTrue(c.diagnostics().writerHeld)
        XCTAssertThrowsError(try c.register(scope: .simulation, now: 3))
    }

    func testUncertainCommitAllowsOnlyCoarseRecoveryResponse() throws {
        let dir = try fixture(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
        let c = try coordinator(dir, owner: owner, mode: .provisionNew, faultAt: .prepared)
        let (h, g) = try connection(c, now: 0)
        let id = UUID()
        XCTAssertThrowsError(try c.prepare(request(g, command: .mockOperation(.hysteresis),
            id: id), on: h, now: 1))
        XCTAssertTrue(c.diagnostics().storageFaultLatched)
        let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
        let bytes = try Data(contentsOf: file)
        let (q, qg) = try recovery(c, owner: owner, now: 2)
        XCTAssertEqual(try c.recoveryQuery(request(qg, command: .recoveryLookup(id)),
            on: q, now: 2).result, .unavailable)
        XCTAssertEqual(try c.recoveryQuery(request(qg, command: .recoveryLookup(UUID()), sequence: 2),
            on: q, now: 2).result, .unavailable)
        XCTAssertTrue(c.diagnostics().storageFaultLatched)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testRecoverySessionNonceExpiryAndRevocation() throws {
        let dir = try fixture(), owner = OfflineFixtureRecoveryOwner(storeID: UUID())
        let c = try coordinator(dir, owner: owner, mode: .provisionNew)
        let (a, ag) = try recovery(c, owner: owner, now: 0)
        let (b, bg) = try recovery(c, owner: owner, now: 0)
        expect(.wrongSession) {
            _ = try c.recoveryQuery(request(ag, command: .recoveryLookup(UUID())), on: b, now: 1)
        }
        expect(.wrongNonce) {
            _ = try c.recoveryQuery(request(ag, command: .recoveryLookup(UUID()), nonce: bg.nonce),
                on: a, now: 1)
        }
        let (q, g) = try recovery(c, owner: owner, now: 2)
        expect(.expired) {
            _ = try c.recoveryQuery(request(g, command: .recoveryLookup(UUID())), on: q, now: 62)
        }
        let (n, ng) = try recovery(c, owner: owner, now: 63)
        c.revokeAll()
        expect(.expired) {
            _ = try c.recoveryQuery(request(ng, command: .recoveryLookup(UUID())), on: n, now: 63)
        }
        XCTAssertFalse(c.diagnostics().clockFaultLatched)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
    }
}
#endif

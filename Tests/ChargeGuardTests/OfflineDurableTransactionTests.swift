import Foundation
import XCTest
import ChargeGuardIPC
@testable import ChargeGuardHelperCore

#if os(macOS)
final class OfflineDurableTransactionTests: XCTestCase {
    private func fixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func owner(_ directory: URL, id: UUID, mode: OfflineStoreMode,
                       faultAt: OfflineWriterPhase? = nil) throws -> OfflineSingleWriterCoordinator {
        try OfflineSingleWriterCoordinator(simulationAllowed: true, directory: directory,
            expectedStoreID: id, mode: mode, faultAt: faultAt)
    }

    private func input(_ c: OfflineSingleWriterCoordinator, id: UUID = UUID(),
                       now: TimeInterval = 0)
        throws -> (OfflineFixtureConnection, Data) {
        let handle = try c.register(scope: .simulation, now: now)
        let grant = try c.open(handle, now: now)
        let request = try OfflineIPCRequest(requestID: id, sessionID: grant.sessionID,
            nonce: grant.nonce, sequence: 1, command: .mockOperation(.hysteresis))
        return (handle, try OfflineIPCCodec.encodeRequest(request))
    }

    private func expect(_ error: OfflineWriterError, _ action: () throws -> Void,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) {
            XCTAssertEqual($0 as? OfflineWriterError, error, file: file, line: line)
        }
    }

    func testExplicitProvisionReopenAndOwnership() throws {
        let dir = try fixture(), id = UUID()
        expect(.storageFailure) { _ = try owner(dir, id: id, mode: .reopenExisting) }
        do {
            let c = try owner(dir, id: id, mode: .provisionNew)
            XCTAssertTrue(c.diagnostics().durableFixture)
            expect(.ownerBusy) { _ = try owner(dir, id: id, mode: .reopenExisting) }
        }
        expect(.storageFailure) { _ = try owner(dir, id: UUID(), mode: .reopenExisting) }
        expect(.storageFailure) { _ = try owner(dir, id: id, mode: .provisionNew) }
        let c = try owner(dir, id: id, mode: .reopenExisting)
        XCTAssertFalse(c.diagnostics().writerHeld)
        XCTAssertFalse(c.diagnostics().executionAuthorized)
    }

    func testReopenAtPreparedDispatchedAcknowledgedCutsNeverReplays() throws {
        for cut in [OfflineWriterPhase.prepared, .dispatched, .acknowledged] {
            let dir = try fixture(), id = UUID()
            do {
                let c = try owner(dir, id: id, mode: .provisionNew)
                let (h, data) = try input(c)
                let token = try c.prepare(data, on: h, now: 1)
                if cut != .prepared { try c.dispatch(token, now: 1) }
                if cut == .acknowledged { try c.acknowledge(token, succeeded: true, now: 1) }
                XCTAssertEqual(c.diagnostics().phase, cut)
            }
            let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
            let bytes = try Data(contentsOf: file)
            let c = try owner(dir, id: id, mode: .reopenExisting)
            XCTAssertEqual(c.diagnostics().phase, .reviewRequired)
            XCTAssertTrue(c.diagnostics().writerHeld)
            XCTAssertEqual(c.diagnostics().admittedCount, 1)
            XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
            let (h, data) = try input(c)
            expect(.reviewRequired) { _ = try c.prepare(data, on: h, now: 1) }
            c.revokeAll()
            XCTAssertTrue(c.diagnostics().writerHeld)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testVerifiedAndAbortedHistoryConsumesIDAcrossOwners() throws {
        for completed in [false, true] {
            let dir = try fixture(), id = UUID(), requestID = UUID()
            do {
                let c = try owner(dir, id: id, mode: .provisionNew)
                let (h, data) = try input(c, id: requestID)
                let token = try c.prepare(data, on: h, now: 1)
                if completed {
                    try c.dispatch(token, now: 1)
                    try c.acknowledge(token, succeeded: true, now: 1)
                    XCTAssertEqual(try c.confirm(token, matches: true, now: 1)?.result, .mockCompleted)
                } else { c.revokeAll() }
            }
            let c = try owner(dir, id: id, mode: .reopenExisting)
            XCTAssertEqual(c.diagnostics().phase, completed ? .verified : .abortedBeforeDispatch)
            XCTAssertFalse(c.diagnostics().writerHeld)
            XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
            let (h, data) = try input(c, id: requestID)
            expect(.replay) { _ = try c.prepare(data, on: h, now: 1) }
            XCTAssertEqual(c.diagnostics().admittedCount, 1)
            // Continue the reopened owner's monotonic fixture clock.
            let (_, fresh) = try input(c, now: 2)
            // Require the intended rejection, not an unrelated clock fault.
            XCTAssertThrowsError(try c.prepare(fresh, on: h, now: 2)) {
                XCTAssertEqual($0 as? OfflineSessionError, .wrongSession)
            }
            XCTAssertFalse(c.diagnostics().clockFaultLatched)
            let (h2, next) = try input(c, now: 3)
            _ = try c.prepare(next, on: h2, now: 3)
            XCTAssertEqual(c.diagnostics().admittedCount, 2)
            XCTAssertFalse(c.diagnostics().clockFaultLatched)
        }
    }

    func testPostRenameUncertaintyAtEveryCommitStopsOwner() throws {
        for phase in [OfflineWriterPhase.prepared, .dispatched, .acknowledged, .verified] {
            let dir = try fixture(), id = UUID()
            let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
            var surviving = Data()
            do {
                let c = try owner(dir, id: id, mode: .provisionNew, faultAt: phase)
                let (h, data) = try input(c)
                if phase == .prepared {
                    expect(.storageFailure) { _ = try c.prepare(data, on: h, now: 1) }
                } else {
                    let token = try c.prepare(data, on: h, now: 1)
                    if phase == .dispatched {
                        expect(.storageFailure) { try c.dispatch(token, now: 1) }
                    } else {
                        try c.dispatch(token, now: 1)
                        if phase == .acknowledged {
                            expect(.storageFailure) { try c.acknowledge(token, succeeded: true, now: 1) }
                        } else {
                            try c.acknowledge(token, succeeded: true, now: 1)
                            expect(.storageFailure) { _ = try c.confirm(token, matches: true, now: 1) }
                        }
                    }
                }
                let state = c.diagnostics()
                XCTAssertTrue(state.storageFaultLatched)
                XCTAssertTrue(state.writerHeld)
                XCTAssertEqual(state.mockDispatchCount, phase == .prepared || phase == .dispatched ? 0 : 1)
                surviving = try Data(contentsOf: file)
                expect(.storageFailure) { _ = try c.register(scope: .simulation, now: 2) }
                c.revokeAll()
                XCTAssertEqual(try Data(contentsOf: file), surviving)
            }
            let c = try owner(dir, id: id, mode: .reopenExisting)
            XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
            XCTAssertEqual(c.diagnostics().admittedCount, 1)
            // The visible verified fixture checkpoint may survive the
            // injected failure. No power-loss persistence is inferred.
            XCTAssertEqual(c.diagnostics().phase, phase == .verified ? .verified : .reviewRequired)
            XCTAssertEqual(try Data(contentsOf: file), surviving)
        }
    }

    func testMissingAndChangedCheckpointFailClosedWithoutOverwrite() throws {
        let dir = try fixture(), id = UUID()
        let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
        do {
            let c = try owner(dir, id: id, mode: .provisionNew)
            let (h, data) = try input(c)
            try FileManager.default.removeItem(at: file)
            expect(.storageFailure) { _ = try c.prepare(data, on: h, now: 1) }
            XCTAssertTrue(c.diagnostics().storageFaultLatched)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
        expect(.storageFailure) { _ = try owner(dir, id: id, mode: .reopenExisting) }
        let other = try fixture()
        let target = other.appendingPathComponent(OfflineTransactionStore.filename)
        do {
            let c = try owner(other, id: id, mode: .provisionNew)
            let (h, data) = try input(c)
            let token = try c.prepare(data, on: h, now: 1)
            let invalid = Data("{}".utf8)
            try invalid.write(to: target)
            expect(.storageFailure) { try c.dispatch(token, now: 1) }
            XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
            XCTAssertEqual(try Data(contentsOf: target), invalid)
        }
        expect(.storageFailure) { _ = try owner(other, id: id, mode: .reopenExisting) }
    }

    func testCheckpointPrivacyAndReviewEvidenceSurvivesReopen() throws {
        let dir = try fixture(), id = UUID()
        let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
        do {
            let c = try owner(dir, id: id, mode: .provisionNew)
            let (h, data) = try input(c)
            let request = try OfflineIPCCodec.decodeRequest(data)
            let token = try c.prepare(data, on: h, now: 1)
            try c.dispatch(token, now: 1)
            c.revokeAll()
            try c.acknowledge(token, succeeded: true, now: 2)
            XCTAssertNil(try c.confirm(token, matches: true, now: 2))
            let bytes = try Data(contentsOf: file)
            let text = String(decoding: bytes, as: UTF8.self)
            XCTAssertFalse(text.contains(request.nonce))
            XCTAssertFalse(text.contains("nonce"))
            XCTAssertTrue(text.contains("synthetic-baseline-v1"))
            XCTAssertTrue(text.contains("reviewRequired"))
            XCTAssertTrue(text.contains("\"acknowledgement\":true"))
            XCTAssertTrue(text.contains("\"readback\":true"))
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
        let c = try owner(dir, id: id, mode: .reopenExisting)
        XCTAssertTrue(c.diagnostics().writerHeld)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
    }

    func testCorruptSchemaAndOversizedCheckpointRejected() throws {
        for oversized in [false, true] {
            let dir = try fixture(), id = UUID()
            do { _ = try owner(dir, id: id, mode: .provisionNew) }
            let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
            let bytes = try Data(contentsOf: file)
            let changed = oversized ? Data(repeating: 32, count: OfflineTransactionStore.maxBytes + 1)
                : Data(String(decoding: bytes, as: UTF8.self).replacingOccurrences(
                    of: "\"schemaVersion\":1", with: "\"schemaVersion\":2").utf8)
            XCTAssertNotEqual(changed, bytes)
            try changed.write(to: file)
            expect(.storageFailure) { _ = try owner(dir, id: id, mode: .reopenExisting) }
            XCTAssertEqual(try Data(contentsOf: file), changed)
        }
    }
}
#endif

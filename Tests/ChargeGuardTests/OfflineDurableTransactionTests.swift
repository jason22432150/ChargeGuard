import Foundation
import XCTest
import CryptoKit
import ChargeGuardIPC
@testable import ChargeGuardHelperCore

#if os(macOS)
import Darwin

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
            let dir = try fixture(), id = UUID(), requestID = UUID()
            do {
                let c = try owner(dir, id: id, mode: .provisionNew)
                let (h, data) = try input(c, id: requestID)
                let token = try c.prepare(data, on: h, now: 1)
                if cut != .prepared { try c.dispatch(token, now: 1) }
                if cut == .acknowledged { try c.acknowledge(token, succeeded: true, now: 1) }
                XCTAssertEqual(c.diagnostics().phase, cut)
            }
            let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
            let bytesBeforeRecovery = try Data(contentsOf: file)
            let c = try owner(dir, id: id, mode: .reopenExisting)
            let expectedPhase: OfflineWriterPhase =
                cut == .prepared ? .abortedBeforeDispatch : .reviewRequired
            XCTAssertEqual(c.diagnostics().phase, expectedPhase)
            XCTAssertEqual(c.diagnostics().writerHeld, cut != .prepared)
            XCTAssertEqual(c.diagnostics().admittedCount, 1)
            XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
            let bytesAfterRecovery = try Data(contentsOf: file)
            if cut == .prepared {
                XCTAssertNotEqual(bytesAfterRecovery, bytesBeforeRecovery)
                XCTAssertTrue(String(decoding: bytesAfterRecovery, as: UTF8.self)
                    .contains("\"phase\":\"abortedBeforeDispatch\""))
            } else {
                XCTAssertEqual(bytesAfterRecovery, bytesBeforeRecovery)
            }
            let (h, data) = try input(c, id: requestID)
            let expectedError: OfflineWriterError =
                cut == .prepared ? .replay : .reviewRequired
            expect(expectedError) { _ = try c.prepare(data, on: h, now: 1) }
            c.revokeAll()
            XCTAssertEqual(c.diagnostics().writerHeld, cut != .prepared)
            XCTAssertEqual(try Data(contentsOf: file), bytesAfterRecovery)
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
            let expectedPhase: OfflineWriterPhase =
                phase == .verified ? .verified :
                phase == .prepared ? .abortedBeforeDispatch : .reviewRequired
            XCTAssertEqual(c.diagnostics().phase, expectedPhase)
            XCTAssertEqual(c.diagnostics().writerHeld,
                           phase == .dispatched || phase == .acknowledged)
            let recoveredBytes = try Data(contentsOf: file)
            if phase == .prepared {
                XCTAssertNotEqual(recoveredBytes, surviving)
                XCTAssertTrue(String(decoding: recoveredBytes, as: UTF8.self)
                    .contains("\"phase\":\"abortedBeforeDispatch\""))
            } else {
                XCTAssertEqual(recoveredBytes, surviving)
            }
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
    // This test-only entry point runs in a fresh XCTest process. The ordinary
    // suite invocation has no marker environment and performs no child work.
    func testCrashChildFixtureEntryPoint() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["CG_OFFLINE_CRASH_CHILD"] == "1" else { return }
        let directory = URL(fileURLWithPath: try XCTUnwrap(env["CG_OFFLINE_CRASH_DIRECTORY"]),
                            isDirectory: true)
        let id = try XCTUnwrap(UUID(uuidString: try XCTUnwrap(env["CG_OFFLINE_CRASH_STORE"])))
        let requestID = try XCTUnwrap(UUID(uuidString: try XCTUnwrap(env["CG_OFFLINE_CRASH_REQUEST"])))
        let cut = try XCTUnwrap(OfflineWriterPhase(rawValue: try XCTUnwrap(env["CG_OFFLINE_CRASH_CUT"])))
        guard [.prepared, .dispatched, .acknowledged, .verified].contains(cut) else {
            XCTFail("Unknown fixture cut"); return
        }
        let c = try owner(directory, id: id, mode: .provisionNew)
        let (h, data) = try input(c, id: requestID)
        let token = try c.prepare(data, on: h, now: 1)
        if cut != .prepared { try c.dispatch(token, now: 1) }
        if cut == .acknowledged || cut == .verified {
            try c.acknowledge(token, succeeded: true, now: 1)
        }
        if cut == .verified {
            guard try c.confirm(token, matches: true, now: 1)?.result == .mockCompleted else {
                XCTFail("Missing synthetic completion"); return
            }
        }
        guard c.diagnostics().phase == cut,
              c.diagnostics().admittedCount == 1,
              c.diagnostics().mockDispatchCount == (cut == .prepared ? 0 : 1) else {
            XCTFail("Incorrect crash cut"); return
        }
        // Retain the actual owner/advisory lock across the marker and sleep.
        // The parent verifies the PID and sends SIGKILL, not graceful exit.
        try withExtendedLifetime(c) {
            let marker = directory.appendingPathComponent("child-ready")
            try Data("\(getpid()):\(cut.rawValue)".utf8).write(to: marker, options: .atomic)
            Thread.sleep(forTimeInterval: 30)
            XCTFail("Crash parent did not terminate the fixture")
        }
    }

    private func xctestExecutable() throws -> URL {
        let locator = Process()
        let pipe = Pipe()
        locator.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        locator.arguments = ["--find", "xctest"]
        locator.standardOutput = pipe
        locator.standardError = FileHandle.nullDevice
        try locator.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        locator.waitUntilExit()
        XCTAssertEqual(locator.terminationStatus, 0)
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else {
            throw OfflineWriterError.storageFailure
        }
        return URL(fileURLWithPath: path)
    }

    func testSubprocessSIGKILLAtFourDurableCuts() throws {
        // A child selected by xctest runs only the entry point, not this test.
        let executable = try xctestExecutable()
        let bundle = Bundle(for: OfflineDurableTransactionTests.self).bundleURL
        XCTAssertEqual(bundle.pathExtension, "xctest")
        for cut in [OfflineWriterPhase.prepared, .dispatched, .acknowledged, .verified] {
            let dir = try fixture(), id = UUID(), requestID = UUID()
            let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
            let marker = dir.appendingPathComponent("child-ready")
            let child = Process()
            child.executableURL = executable
            child.arguments = ["-XCTest", "ChargeGuardTests.OfflineDurableTransactionTests/testCrashChildFixtureEntryPoint",
                               bundle.path]
            var env = ProcessInfo.processInfo.environment
            env["CG_OFFLINE_CRASH_CHILD"] = "1"
            env["CG_OFFLINE_CRASH_DIRECTORY"] = dir.path
            env["CG_OFFLINE_CRASH_STORE"] = id.uuidString
            env["CG_OFFLINE_CRASH_REQUEST"] = requestID.uuidString
            env["CG_OFFLINE_CRASH_CUT"] = cut.rawValue
            child.environment = env
            let log = dir.appendingPathComponent("child.log")
            XCTAssertTrue(FileManager.default.createFile(atPath: log.path, contents: nil,
                attributes: [.posixPermissions: 0o600]))
            let output = try FileHandle(forWritingTo: log)
            defer { try? output.close() }
            child.standardOutput = output
            child.standardError = output
            try child.run()
            defer {
                if child.isRunning {
                    _ = Darwin.kill(child.processIdentifier, SIGKILL)
                    child.waitUntilExit()
                }
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 15
            while child.isRunning && !FileManager.default.fileExists(atPath: marker.path) &&
                ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            guard child.isRunning,
                  let markerBytes = try? Data(contentsOf: marker),
                  String(decoding: markerBytes, as: UTF8.self) == "\(child.processIdentifier):\(cut.rawValue)"
            else {
                let diagnostic = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                XCTFail("Child did not reach \(cut.rawValue): \(diagnostic.suffix(3000))")
                return
            }
            let bytes = try Data(contentsOf: file)
            expect(.ownerBusy) { _ = try owner(dir, id: id, mode: .reopenExisting) }
            XCTAssertEqual(Darwin.kill(child.processIdentifier, SIGKILL), 0)
            child.waitUntilExit()
            XCTAssertEqual(child.terminationReason, .uncaughtSignal)
            XCTAssertEqual(child.terminationStatus, SIGKILL)
            let c = try owner(dir, id: id, mode: .reopenExisting)
            XCTAssertEqual(c.diagnostics().admittedCount, 1)
            XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
            let expectedPhase: OfflineWriterPhase =
                cut == .prepared ? .abortedBeforeDispatch :
                cut == .verified ? .verified : .reviewRequired
            XCTAssertEqual(c.diagnostics().phase, expectedPhase)
            XCTAssertEqual(c.diagnostics().writerHeld,
                           cut == .dispatched || cut == .acknowledged)
            let (h, replay) = try input(c, id: requestID)
            let expectedError: OfflineWriterError =
                cut == .prepared || cut == .verified ? .replay : .reviewRequired
            expect(expectedError) {
                _ = try c.prepare(replay, on: h, now: 1)
            }
            let recoveredBytes = try Data(contentsOf: file)
            if cut == .prepared {
                XCTAssertNotEqual(recoveredBytes, bytes)
                XCTAssertTrue(String(decoding: recoveredBytes, as: UTF8.self)
                    .contains("\"phase\":\"abortedBeforeDispatch\""))
            } else {
                XCTAssertEqual(recoveredBytes, bytes)
            }
            XCTAssertFalse(c.diagnostics().executionAuthorized)
        }
    }

    func testDurableCapacitySurvivesReopenWithoutEviction() throws {
        let dir = try fixture(), id = UUID()
        let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
        let first = UUID()
        do {
            let c = try owner(dir, id: id, mode: .provisionNew)
            let h = try c.register(scope: .simulation, now: 0)
            let g = try c.open(h, now: 0)
            for i in 0..<256 {
                let now = Double(i / 8 * 10 + 1)
                let req = try OfflineIPCRequest(requestID: i == 0 ? first : UUID(),
                    sessionID: g.sessionID, nonce: g.nonce, sequence: UInt64(i + 1),
                    command: .mockOperation(.hysteresis))
                let token = try c.prepare(OfflineIPCCodec.encodeRequest(req), on: h, now: now)
                try c.dispatch(token, now: now)
                try c.acknowledge(token, succeeded: true, now: now)
                _ = try c.confirm(token, matches: true, now: now)
            }
            XCTAssertEqual(c.diagnostics().admittedCount, 256)
            XCTAssertEqual(c.diagnostics().mockDispatchCount, 256)
        }
        let bytes = try Data(contentsOf: file)
        XCTAssertLessThanOrEqual(bytes.count, OfflineTransactionStore.maxBytes)
        let c = try owner(dir, id: id, mode: .reopenExisting)
        let (h, replay) = try input(c, id: first)
        expect(.replay) { _ = try c.prepare(replay, on: h, now: 1) }
        let (h2, fresh) = try input(c, now: 2)
        expect(.capacity) { _ = try c.prepare(fresh, on: h2, now: 2) }
        XCTAssertEqual(c.diagnostics().admittedCount, 256)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
        XCTAssertFalse(c.diagnostics().storageFaultLatched)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    private struct TestCheckpoint: Codable {
        let storeID: UUID
        var entries: [OfflineDurableEntry]
    }
    private struct TestEnvelope: Codable {
        let schemaVersion: Int
        let checkpoint: TestCheckpoint
        let checksum: Data
    }
    private func reseal(_ checkpoint: TestCheckpoint) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let checksum = Data(SHA256.hash(data: try encoder.encode(checkpoint)))
        return try encoder.encode(TestEnvelope(schemaVersion: 1, checkpoint: checkpoint, checksum: checksum))
    }

    func testResealedSemanticInconsistenciesAreRejected() throws {
        let dir = try fixture(), id = UUID()
        let file = dir.appendingPathComponent(OfflineTransactionStore.filename)
        do {
            let c = try owner(dir, id: id, mode: .provisionNew)
            let h = try c.register(scope: .simulation, now: 0)
            let g = try c.open(h, now: 0)
            for sequence in [UInt64(1), 2] {
                let request = try OfflineIPCRequest(requestID: UUID(), sessionID: g.sessionID,
                    nonce: g.nonce, sequence: sequence, command: .mockOperation(.hysteresis))
                let token = try c.prepare(OfflineIPCCodec.encodeRequest(request), on: h, now: 1)
                try c.dispatch(token, now: 1)
                try c.acknowledge(token, succeeded: true, now: 1)
                _ = try c.confirm(token, matches: true, now: 1)
            }
        }
        let original = try Data(contentsOf: file)
        let decoded = try JSONDecoder().decode(TestEnvelope.self, from: original)
        let baseline = decoded.checkpoint
        XCTAssertEqual(try reseal(baseline), original)
        // Generate a correct outer checksum for invalid semantic records.
        // This is validation of invariants, not resistance to an attacker
        // capable of rewriting a completely consistent checkpoint.
        let encoder = JSONEncoder()
        let first = try XCTUnwrap(baseline.entries.first)
        let second = try XCTUnwrap(baseline.entries.last)
        let mutations: [[String: Any]] = [
            ["ordinal": 3],
            ["digest": Data(repeating: 0, count: 32).base64EncodedString()],
            ["originalSnapshot": "different-snapshot"],
            ["acknowledgement": false],
            ["readback": false],
            ["phase": "idle"]
        ]
        var cases: [TestCheckpoint] = []
        for change in mutations {
            var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(second)) as? [String: Any])
            for (key, value) in change { fields[key] = value }
            var bad = baseline
            bad.entries[1] = try JSONDecoder().decode(OfflineDurableEntry.self,
                from: JSONSerialization.data(withJSONObject: fields))
            cases.append(bad)
        }
        var orphan = baseline
        orphan.entries[0].phase = .reviewRequired
        cases.append(orphan)
        // Duplicate ID with valid intent digest and ordinal.
        let duplicate = try OfflineIPCRequest(requestID: first.requestID, sessionID: second.sessionID,
            nonce: String(repeating: "0", count: 64), sequence: second.sequence,
            command: .mockOperation(second.scenario))
        var duplicateEntry = try OfflineDurableEntry(request: duplicate, ordinal: 2)
        duplicateEntry.phase = .verified
        duplicateEntry.acknowledgement = true
        duplicateEntry.readback = true
        var duplicateRecord = baseline
        duplicateRecord.entries[1] = duplicateEntry
        cases.append(duplicateRecord)
        // Different ID, valid digest, but repeated sequence in same session.
        let repeated = try OfflineIPCRequest(requestID: second.requestID, sessionID: first.sessionID,
            nonce: String(repeating: "0", count: 64), sequence: first.sequence,
            command: .mockOperation(second.scenario))
        var repeatedEntry = try OfflineDurableEntry(request: repeated, ordinal: 2)
        repeatedEntry.phase = .verified
        repeatedEntry.acknowledgement = true
        repeatedEntry.readback = true
        var repeatedRecord = baseline
        repeatedRecord.entries[1] = repeatedEntry
        cases.append(repeatedRecord)
        for bad in cases {
            let bytes = try reseal(bad)
            XCTAssertNotEqual(bytes, original)
            try bytes.write(to: file)
            expect(.storageFailure) { _ = try owner(dir, id: id, mode: .reopenExisting) }
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

}
#endif

import Foundation
import XCTest
import ChargeGuardIPC
@testable import ChargeGuardHelperCore
#if os(macOS)
import Darwin

final class DurableRequestReplayLedgerTests: XCTestCase {
    private let peer = PeerIdentity(pid: 123, effectiveUID: 501)
    private var host: NativeHostBinding {
        NativeHostBinding(model: "Mac14,10", architecture: .arm64,
            osVersion: "27.2.1", osBuild: "26B131",
            firmwareVersion: "11881.140.96.0.0")!
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testLedgerRequiresExplicitSimulationOptIn() throws {
        XCTAssertThrowsError(try DurableRequestReplayLedger(directoryURL: fixture(),
            hostBinding: host, simulationAllowed: false)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .simulationRequired)
        }
    }

    func testAcceptedRequestPersistsAcrossRestartAndRotatesSession() throws {
        let root = try fixture()
        let requestID = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        var originalSession: UUID?

        do {
            let ledger = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                        simulationAllowed: true)
            let receipt = try ledger.admit(requestID: requestID, command: .getStatus, now: 1)
            XCTAssertEqual(receipt.sequence, 1)
            originalSession = receipt.sessionID
            XCTAssertEqual(ledger.status().acceptedCount, 1)
        }

        do {
            let ledger = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                        simulationAllowed: true)
            let status = ledger.status()
            XCTAssertNotEqual(status.sessionID, originalSession)
            XCTAssertEqual(status.sessionGeneration, 2)
            XCTAssertEqual(status.lastSequence, 1)

            XCTAssertThrowsError(try ledger.admit(requestID: requestID,
                command: .getStatus, now: 1)) {
                XCTAssertEqual($0 as? RequestReplayAdmissionError, .replayedRequest)
            }

            let next = try ledger.admit(requestID: UUID(), command: .getStatus, now: 2)
            XCTAssertEqual(next.sessionID, status.sessionID)
            XCTAssertEqual(next.sequence, 2)
        }
    }

    func testRequestSecurityGateRejectsReplayAcrossRestart() throws {
        let root = try fixture()
        let requestID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!
        let data = try IPCRequestCodec.encode(IPCRequest(requestID: requestID, command: .getStatus))

        do {
            let ledger = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                        simulationAllowed: true)
            let gate = RequestSecurityGate(service: HelperService(mode: .simulation),
                host: peer, clock: { 1 }, replayAdmission: ledger)
            XCTAssertTrue(gate.handle(data, peer: peer).ok)
        }

        do {
            let ledger = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                        simulationAllowed: true)
            let gate = RequestSecurityGate(service: HelperService(mode: .simulation),
                host: peer, clock: { 1 }, replayAdmission: ledger)
            XCTAssertEqual(gate.handle(data, peer: peer).error, .replayedRequest)
            let fresh = try IPCRequestCodec.encode(IPCRequest(command: .getStatus))
            XCTAssertTrue(gate.handle(fresh, peer: peer).ok)
            XCTAssertEqual(ledger.status().lastSequence, 2)
        }
    }

    func testReplayLedgerFailureLatchesRequestGateClosed() throws {
        struct FailingAdmission: RequestReplayAdmission {
            func admit(requestID: UUID, command: IPCCommand,
                       now: TimeInterval) throws -> RequestReplayReceipt {
                throw RequestReplayAdmissionError.storageFailure
            }
        }

        let gate = RequestSecurityGate(service: HelperService(mode: .simulation),
            host: peer, clock: { 1 }, replayAdmission: FailingAdmission())
        let first = try IPCRequestCodec.encode(IPCRequest(command: .getStatus))
        let second = try IPCRequestCodec.encode(IPCRequest(command: .getStatus))
        XCTAssertEqual(gate.handle(first, peer: peer).error, .internalError)
        XCTAssertEqual(gate.handle(second, peer: peer).error, .internalError)
        let unavailableCount = gate.auditSnapshot().reduce(into: 0) { count, record in
            if record.event == SecurityAuditEvent.replayLedgerUnavailable {
                count += 1
            }
        }
        XCTAssertEqual(unavailableCount, 2)
    }


    func testOwnerLatchesActualRenameFailureAcrossGatesAndDirectAdmission() throws {
        let root = try fixture()
        let checkpoint = root.appendingPathComponent("request-replay-ledger.json")
        let backup = root.appendingPathComponent("saved-checkpoint.json")
        let firstID = UUID()
        do {
            let ledger = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                        simulationAllowed: true)
            _ = try ledger.admit(requestID: firstID, command: .getStatus, now: 1)
            let originalBytes = try Data(contentsOf: checkpoint)
            XCTAssertFalse(ledger.status().storageFaultLatched)

            // A real rename of a regular file over a directory must fail.
            // This only modifies this test's private temporary fixture.
            try FileManager.default.moveItem(at: checkpoint, to: backup)
            try FileManager.default.createDirectory(at: checkpoint, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let gateA = RequestSecurityGate(service: HelperService(mode: .simulation),
                host: peer, clock: { 2 }, replayAdmission: ledger)
            let failed = try IPCRequestCodec.encode(IPCRequest(command: .getStatus))
            XCTAssertEqual(gateA.handle(failed, peer: peer).error, .internalError)
            XCTAssertTrue(ledger.status().storageFaultLatched)
            XCTAssertEqual(ledger.status().lastSequence, 1)
            XCTAssertEqual(ledger.status().acceptedCount, 1)
            XCTAssertFalse(gateA.auditSnapshot().contains { $0.event == .accepted })

            // Remove the obstruction; the owner must remain faulted even
            // though subsequent writes could otherwise succeed.
            try FileManager.default.removeItem(at: checkpoint)
            try FileManager.default.moveItem(at: backup, to: checkpoint)
            let gateB = RequestSecurityGate(service: HelperService(mode: .simulation),
                host: peer, clock: { 3 }, replayAdmission: ledger)
            let fresh = try IPCRequestCodec.encode(IPCRequest(command: .getStatus))
            XCTAssertEqual(gateB.handle(fresh, peer: peer).error, .internalError)
            XCTAssertFalse(gateB.auditSnapshot().contains { $0.event == .accepted })
            XCTAssertTrue(gateB.auditSnapshot().contains { $0.event == .replayLedgerUnavailable })
            XCTAssertThrowsError(try ledger.admit(requestID: UUID(), command: .getStatus, now: 4)) {
                XCTAssertEqual($0 as? RequestReplayAdmissionError, .storageFailure)
            }
            XCTAssertEqual(try Data(contentsOf: checkpoint), originalBytes)
            XCTAssertEqual(ledger.status().lastSequence, 1)
            XCTAssertTrue(ledger.status().fixtureAdvisoryLockHeld)
            XCTAssertFalse(ledger.status().executionAuthorized)
            XCTAssertThrowsError(try DurableRequestReplayLedger(directoryURL: root,
                hostBinding: host, simulationAllowed: true)) {
                XCTAssertEqual($0 as? RequestReplayAdmissionError, .ownerBusy)
            }
        }

        // A new fixture owner validates the surviving checkpoint. This does
        // not imply production recovery or proof against a stale backup.
        let reopened = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                      simulationAllowed: true)
        XCTAssertFalse(reopened.status().storageFaultLatched)
        XCTAssertEqual(reopened.status().lastSequence, 1)
        XCTAssertEqual(reopened.status().sessionGeneration, 2)
        XCTAssertThrowsError(try reopened.admit(requestID: firstID, command: .getStatus, now: 1)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .replayedRequest)
        }
        XCTAssertEqual(try reopened.admit(requestID: UUID(), command: .getStatus, now: 2).sequence, 2)
    }

    func testUncertainCommitAfterRenameCannotBeOverwrittenByFaultedOwner() throws {
        let root = try fixture()
        let checkpoint = root.appendingPathComponent("request-replay-ledger.json")
        let uncertainID = UUID()
        do {
            let ledger = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                simulationAllowed: true, simulateAdmissionDirectorySyncFailure: true)
            let before = try Data(contentsOf: checkpoint)
            let gateA = RequestSecurityGate(service: HelperService(mode: .simulation),
                host: peer, clock: { 1 }, replayAdmission: ledger)
            let request = try IPCRequestCodec.encode(IPCRequest(requestID: uncertainID, command: .getStatus))
            XCTAssertEqual(gateA.handle(request, peer: peer).error, .internalError)
            XCTAssertFalse(gateA.auditSnapshot().contains { $0.event == .accepted })
            XCTAssertTrue(ledger.status().storageFaultLatched)
            XCTAssertEqual(ledger.status().lastSequence, 0)
            XCTAssertEqual(ledger.status().acceptedCount, 0)

            // Actual rename completed before the injected directory-sync
            // failure. No receipt, but a new checkpoint is visible on disk.
            let uncertainBytes = try Data(contentsOf: checkpoint)
            XCTAssertNotEqual(uncertainBytes, before)
            let gateB = RequestSecurityGate(service: HelperService(mode: .simulation),
                host: peer, clock: { 2 }, replayAdmission: ledger)
            let fresh = try IPCRequestCodec.encode(IPCRequest(command: .getStatus))
            XCTAssertEqual(gateB.handle(fresh, peer: peer).error, .internalError)
            XCTAssertFalse(gateB.auditSnapshot().contains { $0.event == .accepted })
            XCTAssertThrowsError(try ledger.admit(requestID: UUID(), command: .getStatus, now: 3)) {
                XCTAssertEqual($0 as? RequestReplayAdmissionError, .storageFailure)
            }
            XCTAssertEqual(try Data(contentsOf: checkpoint), uncertainBytes)
            XCTAssertEqual(ledger.status().lastSequence, 0)
        }

        // In this controlled no-power-loss test the renamed checkpoint
        // survives. The new owner must conservatively consume that ID.
        let reopened = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                      simulationAllowed: true)
        XCTAssertEqual(reopened.status().lastSequence, 1)
        XCTAssertEqual(reopened.status().acceptedCount, 1)
        XCTAssertEqual(reopened.status().sessionGeneration, 2)
        XCTAssertFalse(reopened.status().storageFaultLatched)
        XCTAssertThrowsError(try reopened.admit(requestID: uncertainID, command: .getStatus, now: 1)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .replayedRequest)
        }
        XCTAssertEqual(try reopened.admit(requestID: UUID(), command: .getStatus, now: 2).sequence, 2)
        XCTAssertFalse(reopened.status().productionAvailable)
    }

    func testUnsupportedSchemaAndOversizedCheckpointFailClosed() throws {
        let root = try fixture()
        do {
            _ = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                               simulationAllowed: true)
        }
        let checkpoint = root.appendingPathComponent("request-replay-ledger.json")
        let canonical = String(decoding: try Data(contentsOf: checkpoint), as: UTF8.self)
        let unsupported = canonical.replacingOccurrences(of: "\"schemaVersion\":1",
                                                         with: "\"schemaVersion\":2")
        XCTAssertNotEqual(unsupported, canonical)
        let invalidPayloads = [Data(unsupported.utf8), Data(repeating: 0x20, count: 256 * 1024 + 1)]
        for payload in invalidPayloads {
            try payload.write(to: checkpoint)
            XCTAssertEqual(chmod(checkpoint.path, mode_t(0o600)), 0)
            XCTAssertThrowsError(try DurableRequestReplayLedger(directoryURL: root,
                hostBinding: host, simulationAllowed: true)) {
                XCTAssertEqual($0 as? RequestReplayAdmissionError, .storageFailure)
            }
            XCTAssertEqual(try Data(contentsOf: checkpoint), payload)
        }
    }

    func testLedgerOwnershipLockBlocksIndependentProcess() throws {
        let root = try fixture()
        let ledger = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                    simulationAllowed: true)
        let lockURL = root.appendingPathComponent(".request-replay-ledger.lock")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let script = [
            "import errno, fcntl, os, sys",
            "fd = os.open(sys.argv[1], os.O_RDWR)",
            "try:",
            "    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)",
            "except BlockingIOError as error:",
            "    if error.errno not in (errno.EACCES, errno.EAGAIN):",
            "        raise",
            "    print('blocked')",
            "else:",
            "    print('acquired')",
            "    sys.exit(2)"
        ].joined(separator: "\n")
        process.arguments = ["python3", "-c", script, lockURL.path]

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()

        let output = String(decoding: outputPipe.fileHandleForReading.readDataToEndOfFile(),
                            as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let error = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(),
                           as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, error)
        XCTAssertEqual(output, "blocked")
        XCTAssertTrue(ledger.status().fixtureAdvisoryLockHeld)
    }

    func testOnlyOneLedgerOwnerCanHoldTheFixtureDirectory() throws {
        let root = try fixture()
        var first: DurableRequestReplayLedger? = try DurableRequestReplayLedger(
            directoryURL: root, hostBinding: host, simulationAllowed: true)
        XCTAssertTrue(first?.status().fixtureAdvisoryLockHeld == true)

        XCTAssertThrowsError(try DurableRequestReplayLedger(
            directoryURL: root, hostBinding: host, simulationAllowed: true)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .ownerBusy)
        }

        first = nil
        let second = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                    simulationAllowed: true)
        XCTAssertTrue(second.status().fixtureAdvisoryLockHeld)
    }

    func testHostMismatchAndCorruptCheckpointFailClosed() throws {
        let hostRoot = try fixture()
        do {
            _ = try DurableRequestReplayLedger(directoryURL: hostRoot,
                hostBinding: host, simulationAllowed: true)
        }
        let otherHost = NativeHostBinding(model: "Mac14,10", architecture: .arm64,
            osVersion: "27.2.1", osBuild: "26B132",
            firmwareVersion: "11881.140.96.0.0")!
        XCTAssertThrowsError(try DurableRequestReplayLedger(directoryURL: hostRoot,
            hostBinding: otherHost, simulationAllowed: true)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .hostMismatch)
        }

        let corruptRoot = try fixture()
        var ledger: DurableRequestReplayLedger? = try DurableRequestReplayLedger(
            directoryURL: corruptRoot, hostBinding: host, simulationAllowed: true)
        _ = try ledger?.admit(requestID: UUID(), command: .getStatus, now: 1)
        ledger = nil
        let checkpoint = corruptRoot.appendingPathComponent("request-replay-ledger.json")
        try Data([0x7b, 0x7d]).write(to: checkpoint)
        XCTAssertEqual(chmod(checkpoint.path, mode_t(0o600)), 0)
        XCTAssertThrowsError(try DurableRequestReplayLedger(directoryURL: corruptRoot,
            hostBinding: host, simulationAllowed: true)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .storageFailure)
        }
    }

    func testCapacityDoesNotEvictPreviouslyAcceptedRequestIDs() throws {
        let root = try fixture()
        let ledger = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                    simulationAllowed: true)
        var firstID: UUID?
        for index in 0..<DurableRequestReplayLedger.maximumEntries {
            let id = UUID()
            if index == 0 { firstID = id }
            _ = try ledger.admit(requestID: id, command: .getStatus, now: Double(index))
        }
        XCTAssertEqual(ledger.status().acceptedCount, DurableRequestReplayLedger.maximumEntries)
        let checkpoint = root.appendingPathComponent("request-replay-ledger.json")
        XCTAssertLessThanOrEqual(try Data(contentsOf: checkpoint).count, 256 * 1024)
        XCTAssertThrowsError(try ledger.admit(requestID: UUID(), command: .getStatus, now: 300)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .capacityExceeded)
        }
        XCTAssertThrowsError(try ledger.admit(requestID: try XCTUnwrap(firstID),
            command: .getStatus, now: 301)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .replayedRequest)
        }
    }

    func testClockRegressionLatchesLedgerClosed() throws {
        let root = try fixture()
        let ledger = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                    simulationAllowed: true)
        _ = try ledger.admit(requestID: UUID(), command: .getStatus, now: 10)
        XCTAssertThrowsError(try ledger.admit(requestID: UUID(), command: .getStatus, now: 9)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .invalidClock)
        }
        XCTAssertThrowsError(try ledger.admit(requestID: UUID(), command: .getStatus, now: 11)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .invalidClock)
        }
    }

    func testLockRejectsSymlinkAndHardlink() throws {
        let symlinkRoot = try fixture()
        let symlinkTarget = symlinkRoot.appendingPathComponent("target")
        XCTAssertTrue(FileManager.default.createFile(atPath: symlinkTarget.path, contents: Data(),
            attributes: [.posixPermissions: 0o600]))
        let symlinkLock = symlinkRoot.appendingPathComponent(".request-replay-ledger.lock")
        try FileManager.default.createSymbolicLink(at: symlinkLock, withDestinationURL: symlinkTarget)
        XCTAssertThrowsError(try DurableRequestReplayLedger(directoryURL: symlinkRoot,
            hostBinding: host, simulationAllowed: true)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .storageFailure)
        }

        let hardlinkRoot = try fixture()
        let hardlinkTarget = hardlinkRoot.appendingPathComponent("target")
        XCTAssertTrue(FileManager.default.createFile(atPath: hardlinkTarget.path, contents: Data(),
            attributes: [.posixPermissions: 0o600]))
        let hardlinkLock = hardlinkRoot.appendingPathComponent(".request-replay-ledger.lock")
        XCTAssertEqual(link(hardlinkTarget.path, hardlinkLock.path), 0)
        XCTAssertThrowsError(try DurableRequestReplayLedger(directoryURL: hardlinkRoot,
            hostBinding: host, simulationAllowed: true)) {
            XCTAssertEqual($0 as? RequestReplayAdmissionError, .storageFailure)
        }
    }

    func testLedgerFileIsPrivateAndContainsNoUserOrBatteryIdentifiers() throws {
        let root = try fixture()
        let ledger = try DurableRequestReplayLedger(directoryURL: root, hostBinding: host,
                                                    simulationAllowed: true)
        _ = try ledger.admit(requestID: UUID(), command: .getStatus, now: 1)
        let checkpoint = root.appendingPathComponent("request-replay-ledger.json")
        let lockFile = root.appendingPathComponent(".request-replay-ledger.lock")
        var lockInfo = stat()
        var checkpointInfo = stat()
        XCTAssertEqual(lstat(lockFile.path, &lockInfo), 0)
        XCTAssertEqual(lstat(checkpoint.path, &checkpointInfo), 0)
        for info in [lockInfo, checkpointInfo] {
            XCTAssertEqual(info.st_uid, geteuid())
            XCTAssertEqual(info.st_nlink, 1)
            XCTAssertEqual(info.st_mode & 0o7777, mode_t(0o600))
        }

        let json = String(decoding: try Data(contentsOf: checkpoint), as: UTF8.self)
        XCTAssertFalse(json.contains("serialNumber"))
        XCTAssertFalse(json.contains("hardwareUUID"))
        XCTAssertFalse(json.contains("effectiveUID"))
        XCTAssertFalse(json.contains("processID"))
        XCTAssertFalse(json.contains("batteryPercent"))
        XCTAssertFalse(json.contains("chargePercent"))
        XCTAssertFalse(ledger.status().executionAuthorized)
        XCTAssertFalse(ledger.status().productionAvailable)
    }
}
#endif

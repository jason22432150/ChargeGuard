import Foundation
import XCTest
import ChargeGuardIPC
@testable import ChargeGuardHelperCore

#if os(macOS)
final class OfflineSingleWriterCoordinatorTests: XCTestCase {
    private func connection(_ c: OfflineSingleWriterCoordinator, now: TimeInterval = 0,
                            scope: OfflineSessionScope = .simulation) throws
        -> (OfflineFixtureConnection, OfflineSessionGrant) {
        let handle = try c.register(scope: scope, now: now)
        return (handle, try c.open(handle, now: now))
    }

    private func request(_ grant: OfflineSessionGrant, sequence: UInt64 = 1,
                         id: UUID = UUID(), command: OfflineIPCCommand = .mockOperation(.hysteresis),
                         nonce: String? = nil) throws -> Data {
        try OfflineIPCCodec.encodeRequest(OfflineIPCRequest(requestID: id,
            sessionID: grant.sessionID, nonce: nonce ?? grant.nonce,
            sequence: sequence, command: command))
    }

    private func expect(_ error: OfflineWriterError, _ action: () throws -> Void,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) {
            XCTAssertEqual($0 as? OfflineWriterError, error, file: file, line: line)
        }
    }

    func testExplicitOptInAndTwoConnectionsSingleWriter() throws {
        XCTAssertThrowsError(try OfflineSingleWriterCoordinator())
        let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        let (a, ga) = try connection(c), (b, gb) = try connection(c)
        let token = try c.prepare(request(ga), on: a, now: 1)
        XCTAssertEqual(c.diagnostics().phase, .prepared)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
        let retry = try request(gb)
        expect(.busy) { _ = try c.prepare(retry, on: b, now: 1) }
        XCTAssertThrowsError(try c.prepare(request(ga, sequence: 2), on: a, now: 1))
        try c.dispatch(token, now: 1)
        expect(.invalidPhase) { try c.dispatch(token, now: 1) }
        try c.acknowledge(token, succeeded: true, now: 2)
        XCTAssertTrue(c.diagnostics().writerHeld)
        expect(.busy) { _ = try c.prepare(retry, on: b, now: 2) }
        let reply = try XCTUnwrap(c.confirm(token, matches: true, now: 2))
        XCTAssertEqual(reply.result, .mockCompleted)
        XCTAssertFalse(reply.executionAuthorized)
        XCTAssertEqual(c.diagnostics().phase, .verified)
        XCTAssertFalse(c.diagnostics().writerHeld)
        let next = try c.prepare(retry, on: b, now: 3)
        expect(.staleOperation) { try c.acknowledge(token, succeeded: true, now: 3) }
        try c.dispatch(next, now: 3)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 2)
        XCTAssertFalse(c.diagnostics().productionAvailable)
    }

    func testRevocationWinsBeforeDispatchAndConsumesID() throws {
        let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        let (a, ga) = try connection(c)
        let id = UUID()
        let token = try c.prepare(request(ga, id: id), on: a, now: 1)
        c.revokeAll()
        XCTAssertEqual(c.diagnostics().phase, .abortedBeforeDispatch)
        XCTAssertFalse(c.diagnostics().writerHeld)
        expect(.staleOperation) { try c.dispatch(token, now: 1) }
        let (b, gb) = try connection(c, now: 2)
        expect(.replay) { _ = try c.prepare(request(gb, id: id), on: b, now: 2) }
        _ = try c.prepare(request(gb), on: b, now: 2)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
    }

    func testDispatchWinsBeforeRevocationLateEvidenceCannotUnlock() throws {
        let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        let (a, ga) = try connection(c)
        let token = try c.prepare(request(ga), on: a, now: 1)
        try c.dispatch(token, now: 1)
        c.revokeAll()
        XCTAssertEqual(c.diagnostics().phase, .reviewRequired)
        try c.acknowledge(token, succeeded: true, now: 2)
        XCTAssertNil(try c.confirm(token, matches: true, now: 2))
        let state = c.diagnostics()
        XCTAssertTrue(state.writerHeld)
        XCTAssertTrue(state.acknowledgementObserved)
        XCTAssertTrue(state.readbackObserved)
        XCTAssertEqual(state.mockDispatchCount, 1)
        let (b, gb) = try connection(c, now: 3)
        expect(.reviewRequired) { _ = try c.prepare(request(gb), on: b, now: 3) }
        expect(.invalidPhase) { try c.dispatch(token, now: 3) }
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 1)
    }

    func testDeniedScopeMalformedAndWrongNonceNeverDispatch() throws {
        let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        let (a, ga) = try connection(c, scope: .statusOnly)
        XCTAssertThrowsError(try c.prepare(request(ga), on: a, now: 1))
        expect(.wrongCommand) { _ = try c.prepare(request(ga, command: .syntheticStatus), on: a, now: 1) }
        let (b, gb) = try connection(c, now: 1)
        XCTAssertThrowsError(try c.prepare(Data(), on: b, now: 1))
        XCTAssertThrowsError(try c.prepare(request(gb, nonce: String(repeating: "0", count: 64)),
                                           on: b, now: 1))
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
        XCTAssertEqual(c.diagnostics().admittedCount, 0)
    }

    func testReadbackMismatchAndFailedAckLatchReview() throws {
        for ack in [true, false] {
            let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
            let (a, ga) = try connection(c)
            let token = try c.prepare(request(ga), on: a, now: 1)
            try c.dispatch(token, now: 1)
            try c.acknowledge(token, succeeded: ack, now: 1)
            XCTAssertNil(try c.confirm(token, matches: !ack, now: 2))
            XCTAssertEqual(c.diagnostics().phase, .reviewRequired)
            XCTAssertTrue(c.diagnostics().writerHeld)
            expect(.invalidPhase) { try c.acknowledge(token, succeeded: true, now: 2) }
        }
    }

    func testOutOfOrderReadbackQuarantinesOperation() throws {
        let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        let (a, ga) = try connection(c)
        let token = try c.prepare(request(ga), on: a, now: 1)
        expect(.invalidPhase) { try c.acknowledge(token, succeeded: true, now: 1) }
        try c.dispatch(token, now: 1)
        XCTAssertNil(try c.confirm(token, matches: true, now: 1))
        try c.acknowledge(token, succeeded: true, now: 1)
        XCTAssertEqual(c.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(c.diagnostics().writerHeld)
    }

    func testExpiryAndCloseBeforeOrAfterHandoff() throws {
        for dispatched in [false, true] {
            let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
            let (a, ga) = try connection(c)
            let token = try c.prepare(request(ga), on: a, now: 1)
            if dispatched { try c.dispatch(token, now: 1) }
            _ = try connection(c, now: 61)
            XCTAssertEqual(c.diagnostics().phase, dispatched ? .reviewRequired : .abortedBeforeDispatch)
            XCTAssertEqual(c.diagnostics().writerHeld, dispatched)
            c.close(a)
            XCTAssertEqual(c.diagnostics().mockDispatchCount, dispatched ? 1 : 0)
        }
    }

    func testClockRegressionAfterDispatchBlocksAllNewAdmission() throws {
        let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        let (a, ga) = try connection(c)
        let token = try c.prepare(request(ga), on: a, now: 2)
        try c.dispatch(token, now: 2)
        XCTAssertThrowsError(try c.acknowledge(token, succeeded: true, now: 1))
        XCTAssertEqual(c.diagnostics().phase, .reviewRequired)
        XCTAssertTrue(c.diagnostics().clockFaultLatched)
        XCTAssertThrowsError(try c.register(scope: .simulation, now: 3))
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 1)
    }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var tokens: [OfflineWriterToken] = []
        private var errors: [OfflineWriterError] = []
        func add(_ token: OfflineWriterToken) {
            lock.lock(); defer { lock.unlock() }; tokens.append(token)
        }
        func add(_ error: OfflineWriterError) {
            lock.lock(); defer { lock.unlock() }; errors.append(error)
        }
        func snapshot() -> (Int, [OfflineWriterError]) {
            lock.lock(); defer { lock.unlock() }; return (tokens.count, errors)
        }
    }

    func testConcurrentPrepareOnlyOneWinner() throws {
        let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        let (a, ga) = try connection(c), (b, gb) = try connection(c)
        let requests = [(a, try request(ga)), (b, try request(gb))]
        let results = Results()
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            do { results.add(try c.prepare(requests[i].1, on: requests[i].0, now: 1)) }
            catch let error as OfflineWriterError { results.add(error) }
            catch { results.add(.invalidPhase) }
        }
        let (winners, errors) = results.snapshot()
        XCTAssertEqual(winners, 1)
        XCTAssertEqual(errors, [.busy])
        XCTAssertEqual(c.diagnostics().admittedCount, 1)
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 0)
    }

    func testConcurrentRevokeAndDispatchNeverDispatchTwice() throws {
        for _ in 0..<16 {
            let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
            let (a, ga) = try connection(c)
            let token = try c.prepare(request(ga), on: a, now: 1)
            let results = Results()
            DispatchQueue.concurrentPerform(iterations: 2) { i in
                if i == 0 {
                    do { try c.dispatch(token, now: 1) }
                    catch let error as OfflineWriterError { results.add(error) }
                    catch { results.add(.invalidPhase) }
                } else { c.revokeAll() }
            }
            let state = c.diagnostics()
            let (_, errors) = results.snapshot()
            if state.mockDispatchCount == 0 {
                XCTAssertEqual(state.phase, .abortedBeforeDispatch)
                XCTAssertEqual(errors, [.staleOperation])
            } else {
                XCTAssertEqual(state.mockDispatchCount, 1)
                XCTAssertEqual(state.phase, .reviewRequired)
                XCTAssertTrue(errors.isEmpty)
            }
            XCTAssertThrowsError(try c.dispatch(token, now: 2))
            XCTAssertEqual(c.diagnostics().mockDispatchCount, state.mockDispatchCount)
        }
    }

    func testGlobalAdmissionCapacityDoesNotEvictIDs() throws {
        let c = try OfflineSingleWriterCoordinator(simulationAllowed: true)
        var first: UUID?
        // Use one connection for 256 admissions, with new rate windows.
        let (a, ga) = try connection(c)
        for i in 0..<OfflineSingleWriterCoordinator.maximumAdmissions {
            let now = Double(i / 8 * 10 + 1)
            let id = UUID()
            if i == 0 { first = id }
            let token = try c.prepare(request(ga, sequence: UInt64(i + 1), id: id), on: a, now: now)
            try c.dispatch(token, now: now)
            try c.acknowledge(token, succeeded: true, now: now)
            _ = try c.confirm(token, matches: true, now: now)
        }
        let (b, gb) = try connection(c, now: 320)
        expect(.replay) { _ = try c.prepare(request(gb, id: try XCTUnwrap(first)), on: b, now: 320) }
        expect(.capacity) { _ = try c.prepare(request(gb), on: b, now: 320) }
        XCTAssertEqual(c.diagnostics().mockDispatchCount, 256)
        XCTAssertFalse(c.diagnostics().writerHeld)
    }
}
#endif

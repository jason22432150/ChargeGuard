import Foundation
import XCTest
import ChargeGuardIPC
@testable import ChargeGuardHelperCore

#if os(macOS)
final class OfflineSessionManagerTests: XCTestCase {
    private final class Entropy: @unchecked Sendable {
        private let lock = NSLock()
        private var counter: UInt64 = 0
        func bytes() -> Data {
            lock.lock()
            defer { lock.unlock() }
            counter += 1
            var data = Data(repeating: 0xab, count: 48)
            for i in 0..<8 {
                let byte = UInt8(truncatingIfNeeded: counter >> (i * 8))
                data[i] = byte
                data[16+i] = byte
            }
            return data
        }
    }
    private func manager() throws -> OfflineSessionManager {
        let entropy = Entropy()
        return try OfflineSessionManager(simulationAllowed: true, entropy: { entropy.bytes() })
    }
    private func request(_ grant: OfflineSessionGrant, sequence: UInt64 = 1,
                         id: UUID = UUID(), command: OfflineIPCCommand = .syntheticStatus,
                         nonce: String? = nil, sessionID: UUID? = nil) throws -> Data {
        try OfflineIPCCodec.encodeRequest(OfflineIPCRequest(requestID: id,
            sessionID: sessionID ?? grant.sessionID, nonce: nonce ?? grant.nonce,
            sequence: sequence, command: command))
    }
    private func expect(_ error: OfflineSessionError, _ action: () throws -> Void,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) {
            XCTAssertEqual($0 as? OfflineSessionError, error, file: file, line: line)
        }
    }

    func testOptInAndSystemEntropy() throws {
        expect(.simulationRequired) { _ = try OfflineSessionManager() }
        let m = try OfflineSessionManager(simulationAllowed: true)
        let a = try m.register(scope: .simulation, now: 0)
        let b = try m.register(scope: .simulation, now: 0)
        let ga = try m.open(a, now: 0), gb = try m.open(b, now: 0)
        XCTAssertNotEqual(ga.sessionID, gb.sessionID)
        XCTAssertNotEqual(ga.nonce, gb.nonce)
        XCTAssertEqual(ga.nonce.utf8.count, 64)
        XCTAssertFalse(ga.executionAuthorized)
        XCTAssertFalse(m.diagnostics().productionAvailable)
        XCTAssertEqual(PeerAuthorization.productionScope(), .denied)
    }

    func testEntropyFailureAndCollisionFailClosed() throws {
        let bad = try OfflineSessionManager(simulationAllowed: true, entropy: { Data() })
        let a = try bad.register(scope: .simulation, now: 0)
        expect(.entropyFailure) { _ = try bad.open(a, now: 0) }
        expect(.alreadyOpened) { _ = try bad.open(a, now: 0) }
        let throwing = try OfflineSessionManager(simulationAllowed: true, entropy: {
            throw OfflineSessionError.entropyFailure
        })
        let b = try throwing.register(scope: .simulation, now: 0)
        expect(.entropyFailure) { _ = try throwing.open(b, now: 0) }
        let m = try OfflineSessionManager(simulationAllowed: true, entropy: { Data(repeating: 7, count: 48) })
        let first = try m.register(scope: .simulation, now: 0)
        _ = try m.open(first, now: 0)
        m.close(first)
        let second = try m.register(scope: .simulation, now: 1)
        expect(.collision) { _ = try m.open(second, now: 1) }
        XCTAssertEqual(m.diagnostics().activeSessions, 0)
    }

    func testSequenceReplayBusyAndCompletionIdentity() throws {
        let m = try manager()
        let c = try m.register(scope: .simulation, now: 0)
        let grant = try m.open(c, now: 0)
        let id = UUID()
        expect(.invalidSequence) { _ = try m.reserve(request(grant, sequence: 2), on: c, now: 1) }
        let pending = try m.reserve(request(grant, id: id), on: c, now: 1)
        XCTAssertFalse(pending.executionAuthorized)
        expect(.busy) { _ = try m.reserve(request(grant), on: c, now: 1) }
        try m.finish(pending, on: c, admitted: false, now: 1)
        let accepted = try m.reserve(request(grant, id: id), on: c, now: 1)
        expect(.invalidReservation) { try m.finish(pending, on: c, admitted: true, now: 1) }
        try m.finish(accepted, on: c, admitted: true, now: 1)
        expect(.replay) { _ = try m.reserve(request(grant, sequence: 2, id: id), on: c, now: 1) }
        expect(.invalidSequence) { _ = try m.reserve(request(grant), on: c, now: 1) }
        let next = try m.reserve(request(grant, sequence: 2), on: c, now: 1)
        try m.finish(next, on: c, admitted: true, now: 1)
        XCTAssertEqual(m.diagnostics().inFlight, 0)
        XCTAssertEqual(OfflineSessionManager.nextSequence(after: UInt64.max - 1), UInt64.max)
        XCTAssertNil(OfflineSessionManager.nextSequence(after: UInt64.max))
        XCTAssertNil(OfflineSessionManager.nextSequence(after: 0))
    }

    func testCrossConnectionWrongNonceAndNoRehandshake() throws {
        let m = try manager()
        let a = try m.register(scope: .simulation, now: 0)
        let b = try m.register(scope: .simulation, now: 0)
        let ga = try m.open(a, now: 0), gb = try m.open(b, now: 0)
        expect(.wrongSession) { _ = try m.reserve(request(ga), on: b, now: 1) }
        expect(.alreadyOpened) { _ = try m.open(b, now: 1) }
        expect(.wrongNonce) { _ = try m.reserve(request(ga, nonce: gb.nonce), on: a, now: 1) }
        expect(.expired) { _ = try m.reserve(request(ga), on: a, now: 1) }
        XCTAssertEqual(m.diagnostics().activeSessions, 0)
        m.close(a)
        expect(.unknownConnection) { _ = try m.open(a, now: 1) }
    }

    func testScopeAndUnopenedConnection() throws {
        let m = try manager()
        let a = try m.register(scope: .statusOnly, now: 0)
        let b = try m.register(scope: .recoveryOnly, now: 0)
        let ga = try m.open(a, now: 0)
        expect(.noSession) { _ = try m.reserve(request(ga), on: b, now: 1) }
        let gb = try m.open(b, now: 1)
        expect(.denied) { _ = try m.reserve(request(ga, command: .mockOperation(.hysteresis)), on: a, now: 1) }
        expect(.denied) { _ = try m.reserve(request(gb), on: b, now: 1) }
        let status = try m.reserve(request(ga), on: a, now: 1)
        let history = try m.reserve(request(gb, command: .recoveryLookup(UUID())), on: b, now: 1)
        expect(.invalidReservation) { try m.finish(status, on: b, admitted: true, now: 1) }
        try m.finish(status, on: a, admitted: true, now: 1)
        try m.finish(history, on: b, admitted: true, now: 1)
    }

    func testIdleAndAbsoluteExpiry() throws {
        let m = try manager()
        let c = try m.register(scope: .simulation, now: 0)
        let g = try m.open(c, now: 0)
        let p = try m.reserve(request(g), on: c, now: 59)
        // Pending work does not extend idle life until admitted completion.
        expect(.invalidReservation) { try m.finish(p, on: c, admitted: true, now: 60) }
        expect(.expired) { _ = try m.reserve(request(g), on: c, now: 60) }
        let d = try m.register(scope: .simulation, now: 100)
        let h = try m.open(d, now: 100)
        for i in 1...17 {
            let now = 100.0 + Double(i * 50)
            let reservation = try m.reserve(request(h, sequence: UInt64(i)), on: d, now: now)
            try m.finish(reservation, on: d, admitted: true, now: now)
        }
        expect(.expired) { _ = try m.reserve(request(h, sequence: 18), on: d, now: 1000) }
    }

    func testConnectionAndSessionCapacity() throws {
        let m = try manager()
        let handles = try (0..<8).map { _ in try m.register(scope: .simulation, now: 0) }
        expect(.capacity) { _ = try m.register(scope: .simulation, now: 0) }
        for i in 0..<4 { _ = try m.open(handles[i], now: 0) }
        expect(.capacity) { _ = try m.open(handles[4], now: 0) }
        m.close(handles[0])
        _ = try m.open(handles[4], now: 1)
        XCTAssertEqual(m.diagnostics().activeSessions, 4)
        _ = try m.register(scope: .simulation, now: 1)
        XCTAssertEqual(m.diagnostics().connections, 8)
    }

    func testRateCountsMalformedAndGlobalAcrossConnections() throws {
        let m = try manager()
        let a = try m.register(scope: .simulation, now: 0)
        let grant = try m.open(a, now: 0)
        for _ in 0..<15 { XCTAssertThrowsError(try m.reserve(Data(), on: a, now: 0)) }
        expect(.rateLimited) { _ = try m.reserve(request(grant), on: a, now: 0) }
        let p = try m.reserve(request(grant), on: a, now: 10)
        try m.finish(p, on: a, admitted: true, now: 10)

        let global = try manager()
        let handles = try (0..<4).map { _ in try global.register(scope: .simulation, now: 0) }
        for handle in handles {
            _ = try global.open(handle, now: 0)
            for _ in 0..<15 { XCTAssertThrowsError(try global.reserve(Data(), on: handle, now: 0)) }
        }
        let extra = try global.register(scope: .simulation, now: 0)
        global.close(handles[0])
        expect(.rateLimited) { _ = try global.open(extra, now: 0) }
        _ = try global.open(extra, now: 10)
    }

    func testRevocationAndClockFaultInvalidatePending() throws {
        let m = try manager()
        let a = try m.register(scope: .simulation, now: 1)
        let g = try m.open(a, now: 1)
        let p = try m.reserve(request(g), on: a, now: 2)
        m.revokeAll()
        expect(.invalidReservation) { try m.finish(p, on: a, admitted: true, now: 2) }
        expect(.alreadyOpened) { _ = try m.open(a, now: 2) }
        let b = try m.register(scope: .simulation, now: 2)
        _ = try m.open(b, now: 2)
        expect(.clockFault) { _ = try m.register(scope: .simulation, now: 1) }
        expect(.clockFault) { _ = try m.register(scope: .simulation, now: 3) }
        XCTAssertTrue(m.diagnostics().clockFaultLatched)
        XCTAssertEqual(m.diagnostics().activeSessions, 0)
        let other = try manager()
        expect(.clockFault) { _ = try other.register(scope: .simulation, now: .nan) }
    }

    func testLifetimeIssuedCapacityAndFreshManager() throws {
        let m = try manager()
        var first: OfflineSessionGrant?
        for i in 0..<OfflineSessionManager.maxIssued {
            let now = Double(i * 10)
            let c = try m.register(scope: .simulation, now: now)
            let g = try m.open(c, now: now)
            if i == 0 { first = g }
            m.close(c)
        }
        let c = try m.register(scope: .simulation, now: 3000)
        expect(.capacity) { _ = try m.open(c, now: 3000) }
        let fresh = try OfflineSessionManager(simulationAllowed: true)
        let new = try fresh.register(scope: .simulation, now: 0)
        let g = try fresh.open(new, now: 0)
        XCTAssertNotEqual(g.sessionID, first?.sessionID)
        let old = try XCTUnwrap(first)
        expect(.wrongSession) { _ = try fresh.reserve(request(old), on: new, now: 0) }
    }
}
#endif

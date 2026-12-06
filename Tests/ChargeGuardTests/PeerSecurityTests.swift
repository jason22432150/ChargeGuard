import Foundation
import XCTest
import ChargeGuardIPC
import ChargeGuardHelperCore
#if os(macOS)
import ChargeGuardXPC
import Security
#endif

final class PeerSecurityTests: XCTestCase {
    let host = PeerIdentity(pid: 123, effectiveUID: 501)
    // A deterministic clock protected independently for Sendable closure.
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Double = 0
        func set(_ time: Double) { lock.lock(); value = time; lock.unlock() }
        func read() -> Double { lock.lock(); defer { lock.unlock() }; return value }
    }
    func gate(_ clock: Clock, mode: HelperMode = .simulation) -> RequestSecurityGate {
        RequestSecurityGate(service: HelperService(mode: mode), host: host, clock: { clock.read() })
    }
    func request(_ command: IPCCommand = .getStatus) throws -> Data {
        try IPCRequestCodec.encode(IPCRequest(command: command, scenario: command == .runScenario ? .sleepWake : nil))
    }
    func testIdentityAndProductionDeny() {
        XCTAssertEqual(PeerAuthorization.productionScope(), .denied)
        XCTAssertEqual(PeerAuthorization.anonymousTest(peer: host, host: host, mode: .simulation), .simulation)
        XCTAssertEqual(PeerAuthorization.anonymousTest(peer: .init(pid: 124, effectiveUID: 501), host: host, mode: .simulation), .denied)
        XCTAssertEqual(PeerAuthorization.anonymousTest(peer: .init(pid: 123, effectiveUID: 502), host: host, mode: .simulation), .denied)
        XCTAssertFalse(PeerAuthorization.permits(.getStatus, scope: .denied))
        XCTAssertEqual(ActiveUserPolicy.compare(peer: host, consoleUID: nil), .unknown)
        XCTAssertEqual(ActiveUserPolicy.compare(peer: host, consoleUID: 0), .unknown)
        XCTAssertEqual(ActiveUserPolicy.compare(peer: host, consoleUID: 502), .mismatch)
        XCTAssertEqual(ActiveUserPolicy.compare(peer: host, consoleUID: 501), .matches)
    }
    func testSigningConfigurationRejectsInjection() throws {
        let identity = try XCTUnwrap(SigningIdentity(teamID: "ABCD123456", bundleID: "org.example.chargeguard"))
        XCTAssertTrue(identity.candidateRequirement.contains("anchor apple generic"))
        XCTAssertTrue(identity.candidateRequirement.contains("ABCD123456"))
        XCTAssertNil(SigningIdentity(teamID: "bad", bundleID: "org.example"))
        XCTAssertNil(SigningIdentity(teamID: "ABCD123456", bundleID: "org.example\" or true"))
        XCTAssertNil(SigningIdentity(teamID: "ABCD123456", bundleID: "org..example"))
        XCTAssertEqual(PeerAuthorization.productionScope(), .denied)
    }
    #if os(macOS)
    func testCandidateXPCSigningRequirementsCompileForNumericTeamID() {
        // Team IDs may begin with a digit. The generated requirement quotes
        // the OU value so the Security requirement parser handles it safely.
        let app = SigningIdentity(teamID: "1ABCD23456", bundleID: "org.example.chargeguard")!
        let helper = SigningIdentity(teamID: "1ABCD23456", bundleID: "org.example.chargeguard.helper")!
        for identity in [app, helper] {
            var requirement: SecRequirement?
            let status = SecRequirementCreateWithString(
                identity.candidateRequirement as CFString, SecCSFlags(), &requirement)
            XCTAssertEqual(status, errSecSuccess)
            XCTAssertNotNil(requirement)
        }
        // Parsing a candidate requirement is not peer authentication.
        XCTAssertEqual(PeerAuthorization.productionScope(), .denied)
    }
    #endif

    func testReplayCacheIsProcessLocalAndProductionRemainsDenied() throws {
        let clock = Clock()
        let id = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        let data = try IPCRequestCodec.encode(IPCRequest(requestID: id, command: .getStatus))
        XCTAssertTrue(gate(clock).handle(data, peer: host).ok)
        // A new gate represents a helper process restart. The current test
        // cache is intentionally memory-only; production must add durable
        // session/sequence replay protection before enabling any write scope.
        XCTAssertTrue(gate(clock).handle(data, peer: host).ok)
        XCTAssertEqual(PeerAuthorization.productionScope(), .denied)
    }

    func testScopeAndReplay() throws {
        let clock = Clock()
        let g = gate(clock)
        let data = try request(.runScenario)
        let foreign = g.handle(data, peer: .init(pid: 124, effectiveUID: 501))
        XCTAssertEqual(foreign.error, .unauthorizedPeer)
        XCTAssertTrue(g.handle(data, peer: host).ok)
        XCTAssertEqual(g.handle(data, peer: host).error, .replayedRequest)
        clock.set(100)
        XCTAssertEqual(g.handle(data, peer: host).error, .replayedRequest)
        XCTAssertEqual(gate(clock, mode: .statusOnly).handle(data, peer: host).error, .simulationDisabled)
    }
    func testRateIncludesMalformedAndDuplicate() throws {
        let clock = Clock()
        let g = gate(clock)
        let data = try request()
        XCTAssertTrue(g.handle(data, peer: host).ok)
        XCTAssertEqual(g.handle(data, peer: host).error, .replayedRequest)
        for _ in 2..<RequestSecurityGate.maximumRequestsPerWindow {
            XCTAssertEqual(g.handle(Data(), peer: host).error, .emptyRequest)
        }
        let fresh = try request()
        XCTAssertEqual(g.handle(fresh, peer: host).error, .rateLimited)
        clock.set(9.999)
        XCTAssertEqual(g.handle(fresh, peer: host).error, .rateLimited)
        clock.set(10)
        XCTAssertTrue(g.handle(fresh, peer: host).ok)
    }
    func testCapacityDoesNotEvictIDsAndAuditBounded() throws {
        let clock = Clock()
        let g = gate(clock)
        let first = try request()
        XCTAssertTrue(g.handle(first, peer: host).ok)
        for i in 1..<RequestSecurityGate.maximumRequestIDs {
            clock.set(Double(i) * 10)
            XCTAssertTrue(g.handle(try request(), peer: host).ok)
        }
        clock.set(3000)
        XCTAssertEqual(g.handle(try request(), peer: host).error, .sessionCapacityExceeded)
        XCTAssertEqual(g.handle(first, peer: host).error, .replayedRequest)
        let audit = g.auditSnapshot()
        XCTAssertEqual(audit.count, RequestSecurityGate.maximumAuditRecords)
        XCTAssertEqual(audit.last?.event, .replayedRequest)
        let json = try JSONEncoder().encode(audit)
        let string = String(decoding: json, as: UTF8.self)
        XCTAssertFalse(string.contains("requestID"))
        XCTAssertFalse(string.contains("effectiveUID"))
        XCTAssertFalse(string.contains("pid"))
    }
    func testClockFaultLatched() throws {
        let clock = Clock()
        clock.set(10)
        let g = gate(clock)
        XCTAssertTrue(g.handle(try request(), peer: host).ok)
        clock.set(9)
        XCTAssertEqual(g.handle(try request(), peer: host).error, .securityClockFault)
        clock.set(20)
        XCTAssertEqual(g.handle(try request(), peer: host).error, .securityClockFault)
    }
    func testConcurrentReplayAdmissionIsAtomic() throws {
        let clock = Clock()
        let g = gate(clock)
        let data = try request()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            _ = g.handle(data, peer: self.host)
        }
        let events = g.auditSnapshot().map(\.event)
        XCTAssertEqual(events.filter { $0 == .accepted }.count, 1)
        XCTAssertEqual(events.filter { $0 == .replayedRequest }.count, 7)
    }
    #if os(macOS)
    func testReplayAcrossAnonymousConnections() throws {
        let server = AnonymousXPCServer()
        defer { server.stop() }
        let request = try IPCRequest(command: .getStatus)
        let done = expectation(description: "replay across connections")
        AnonymousXPCClient.send(request, to: server.endpoint) { first in
            do {
                _ = try first.get()
                AnonymousXPCClient.send(request, to: server.endpoint) { second in
                    do {
                        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: second.get()) as? [String: Any])
                        XCTAssertEqual(object["ok"] as? Bool, false)
                        XCTAssertEqual(object["error"] as? String, "replayedRequest")
                        XCTAssertEqual(object["executionAuthorized"] as? Bool, false)
                    } catch { XCTFail("\(error)") }
                    done.fulfill()
                }
            } catch { XCTFail("\(error)"); done.fulfill() }
        }
        wait(for: [done], timeout: 12)
    }
    #endif
}

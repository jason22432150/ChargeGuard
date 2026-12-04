import Foundation
import XCTest
import ChargeGuardHelperCore
import ChargeGuardIPC
#if os(macOS)
import ServiceManagement
#endif

final class HelperLifecycleTests: XCTestCase {
    func step(_ event: LifecycleEvent, _ now: Double, _ memory: LifecycleMemory = .init()) -> LifecycleDecision {
        let d = HelperLifecycle.advance(event, memory: memory, now: now, simulationAllowed: true)
        XCTAssertFalse(d.registrationAuthorized)
        XCTAssertFalse(d.executionAuthorized)
        return d
    }
    func enabled() -> LifecycleDecision { step(.observe(.enabled), 0) }
    func testDefaultReadOnlyAndNoMutation() {
        let observed = HelperLifecycle.advance(.observe(.enabled), now: 0)
        XCTAssertEqual(observed.nextMemory.status, .unavailable)
        XCTAssertEqual(observed.action, .none)
        let request = HelperLifecycle.advance(.requestRegistration, memory: observed.nextMemory, now: 1)
        XCTAssertEqual(request.reason, .simulationRequired)
        XCTAssertFalse(request.registrationAuthorized)
    }
    func testRegistrationApprovalAndHealthAreSeparate() {
        var manager = MockServiceManager()
        var d = step(.observe(manager.status), 0)
        d = step(.requestRegistration, 1, d.nextMemory)
        XCTAssertEqual(d.action, .registerMock)
        XCTAssertEqual(d.nextMemory.registration, .notRegistered)
        XCTAssertEqual(step(.requestRegistration, 1, d.nextMemory).action, .none)
        manager.apply(d)
        d = step(.observe(manager.status), 2, d.nextMemory)
        XCTAssertEqual(d.nextMemory.status, .approvalRequired)
        XCTAssertEqual(step(.checkHealth, 3, d.nextMemory).action, .none)
        manager.approve()
        d = step(.observe(manager.status), 4, d.nextMemory)
        XCTAssertEqual(d.nextMemory.status, .checking)
        d = step(.checkHealth, 5, d.nextMemory)
        XCTAssertEqual(d.action, .probeMock)
        d = step(.probe(.init(attemptID: 1, version: IPCProtocol.version, reachable: true)), 6, d.nextMemory)
        XCTAssertEqual(d.nextMemory.status, .mockReady)
        XCTAssertEqual(d.action, .none)
    }
    func testEnabledDoesNotMeanReadyAndIncompatibleVersion() {
        let observed = enabled()
        XCTAssertEqual(observed.nextMemory.status, .checking)
        let probe = step(.checkHealth, 1, observed.nextMemory)
        let bad = step(.probe(.init(attemptID: 1, version: 99, reachable: true)), 2, probe.nextMemory)
        XCTAssertEqual(bad.nextMemory.status, .incompatible)
        XCTAssertEqual(step(.tick, 100, bad.nextMemory).action, .none)
    }
    func testTimeoutAndBoundedRetry() {
        var d = step(.checkHealth, 1, enabled().nextMemory)
        XCTAssertEqual(d.probeID, 1)
        d = step(.tick, 6, d.nextMemory)
        XCTAssertEqual(d.reason, .probeTimedOut)
        XCTAssertEqual(d.nextMemory.retryAt, 8)
        XCTAssertEqual(step(.tick, 7, d.nextMemory).reason, .retryDeferred)
        d = step(.tick, 8, d.nextMemory)
        XCTAssertEqual(d.probeID, 2)
        d = step(.probe(.init(attemptID: 2, version: 1, reachable: false)), 9, d.nextMemory)
        XCTAssertEqual(d.nextMemory.retryAt, 13)
        d = step(.tick, 13, d.nextMemory)
        XCTAssertEqual(d.probeID, 3)
        d = step(.tick, 18, d.nextMemory)
        XCTAssertEqual(d.reason, .retryExhausted)
        XCTAssertEqual(d.nextMemory.status, .fault)
        XCTAssertEqual(step(.observe(.enabled), 19, d.nextMemory).reason, .faultLatched)
    }
    func testLateAndWrongProbeCannotMarkReady() {
        let p = step(.checkHealth, 1, enabled().nextMemory)
        let wrong = step(.probe(.init(attemptID: 2, version: 1, reachable: true)), 2, p.nextMemory)
        XCTAssertEqual(wrong.reason, .staleProbe)
        let late = step(.probe(.init(attemptID: 1, version: 1, reachable: true)), 6, wrong.nextMemory)
        XCTAssertEqual(late.reason, .probeTimedOut)
        XCTAssertNil(late.nextMemory.lastHealthyAt)
    }
    func testApprovalRevocationInvalidatesHealthAndPendingProbe() {
        let p = step(.checkHealth, 1, enabled().nextMemory)
        let revoked = step(.observe(.requiresApproval), 2, p.nextMemory)
        XCTAssertNil(revoked.nextMemory.pendingProbe)
        XCTAssertEqual(revoked.nextMemory.status, .approvalRequired)
        let stale = step(.probe(.init(attemptID: 1, version: 1, reachable: true)), 3, revoked.nextMemory)
        XCTAssertEqual(stale.reason, .staleProbe)
        let approved = step(.observe(.enabled), 4, stale.nextMemory)
        XCTAssertEqual(step(.checkHealth, 5, approved.nextMemory).probeID, 2)
    }
    func testHealthExpiryAndReadOnlyIsolation() {
        let p = step(.checkHealth, 1, enabled().nextMemory)
        let ready = step(.probe(.init(attemptID: 1, version: 1, reachable: true)), 2, p.nextMemory)
        XCTAssertEqual(step(.tick, 31, ready.nextMemory).action, .none)
        XCTAssertEqual(step(.tick, 32, ready.nextMemory).action, .probeMock)
        let readOnly = HelperLifecycle.advance(.observe(.enabled), memory: ready.nextMemory, now: 3)
        XCTAssertEqual(readOnly.nextMemory.status, .unavailable)
        XCTAssertNil(readOnly.nextMemory.lastHealthyAt)
    }
    func testReadOnlyTransitionCannotReuseOldProbeID() {
        let first = step(.checkHealth, 1, enabled().nextMemory)
        let readOnly = HelperLifecycle.advance(.observe(.enabled), memory: first.nextMemory, now: 2)
        let observed = step(.observe(.enabled), 3, readOnly.nextMemory)
        let second = step(.checkHealth, 4, observed.nextMemory)
        XCTAssertEqual(second.probeID, 2)
        let stale = step(.probe(.init(attemptID: 1, version: 1, reachable: true)), 5, second.nextMemory)
        XCTAssertEqual(stale.reason, .staleProbe)
        XCTAssertNotEqual(stale.nextMemory.status, .mockReady)
    }
    func testRemovalWaitsForObservation() {
        var manager = MockServiceManager(status: .enabled)
        let d = step(.requestRemoval, 1, enabled().nextMemory)
        XCTAssertEqual(d.action, .unregisterMock)
        XCTAssertEqual(d.nextMemory.registration, .enabled)
        XCTAssertEqual(step(.checkHealth, 2, d.nextMemory).action, .none)
        manager.apply(d)
        let removed = step(.observe(manager.status), 3, d.nextMemory)
        XCTAssertEqual(removed.nextMemory.status, .notRegistered)
        XCTAssertEqual(removed.nextMemory.pendingRegistration, .none)
    }
    func testInvalidClockFault() {
        let d = step(.observe(.enabled), 10)
        XCTAssertEqual(step(.tick, 9, d.nextMemory).reason, .invalidClock)
        XCTAssertEqual(step(.tick, .nan).nextMemory.status, .fault)
    }
    #if os(macOS)
    func testNativeStatusMappingOnly() {
        XCTAssertEqual(ServiceManagementAdapter.map(.notRegistered), .notRegistered)
        XCTAssertEqual(ServiceManagementAdapter.map(.requiresApproval), .requiresApproval)
        XCTAssertEqual(ServiceManagementAdapter.map(.enabled), .enabled)
        XCTAssertEqual(ServiceManagementAdapter.map(.notFound), .notFound)
    }
    #endif
}

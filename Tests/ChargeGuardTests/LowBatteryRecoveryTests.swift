import Foundation
import XCTest
import ChargeGuardCore

final class LowBatteryRecoveryTests: XCTestCase {
    func input(_ soc: Double, source: ReadingSource = .mock, power: PowerSource = .adapter,
               limits: ChargeLimits? = nil, thermal: ThermalSettings = .defaults(),
               temp: Double? = nil, freshness: Freshness = .fresh) -> PolicyInput {
        let settings = PolicySettings(enabled: true, limits: limits ?? PolicySettings.defaults().limits,
            aboveLimitMode: .discharge, thermal: thermal)
        let snapshot = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: 0), source: source,
            presence: .present, powerSource: power, chargePercent: soc, isCharging: false,
            adapterConnection: .connected)
        return .init(settings: settings, freshness: freshness, snapshot: snapshot,
            thermalSample: temp.map { ThermalSample(celsius: $0, acquiredAt: 0) }, monotonicNow: 0)
    }

    func testLowBoundariesAndRealReadOnly() {
        for (soc, expected) in [(0.0, LowBatteryLevel.critical), (10, .critical),
                                (10.001, .low), (20, .low), (20.001, .normal)] {
            let result = PolicyEngine.evaluate(input(soc, source: .ioPowerSources))
            XCTAssertEqual(result.lowBattery.level, expected)
            XCTAssertEqual(result.intent, .none)
            XCTAssertFalse(result.executionAuthorized)
        }
        XCTAssertEqual(PolicyEngine.evaluate(input(10, freshness: .stale)).lowBattery.level, .unavailable)
    }
    func testLowPreventsNewAndContinuingDischarge() throws {
        let limits = try ChargeLimits(lower: 10, upper: 15)
        let held = PolicyEngine.evaluate(input(20, limits: limits))
        XCTAssertEqual(held.intent, .inhibitCharging)
        XCTAssertEqual(held.reason, .lowBatteryDischargeProhibited)
        let started = PolicyEngine.evaluate(input(21, limits: limits))
        XCTAssertEqual(started.intent, .forceDischarge)
        let stopped = PolicyEngine.evaluate(input(19, power: .battery, limits: limits), memory: started.nextMemory)
        XCTAssertEqual(stopped.reason, .lowBatteryDischargeInterrupted)
        XCTAssertEqual(stopped.intent, .restoreAdapter)
        XCTAssertFalse(stopped.executionAuthorized)
    }
    func testCriticalThermalConflict() throws {
        let thermal = try ThermalSettings(enabled: true)
        let hot = PolicyEngine.evaluate(input(10, thermal: thermal, temp: 41))
        XCTAssertTrue(hot.lowBattery.thermalConflict)
        XCTAssertTrue(hot.thermal.inhibitRequired)
        XCTAssertEqual(hot.intent, .inhibitCharging)
        let start = PolicyEngine.evaluate(input(95, thermal: thermal, temp: 35))
        let interrupted = PolicyEngine.evaluate(input(5, power: .battery, thermal: thermal, temp: 41), memory: start.nextMemory)
        XCTAssertEqual(interrupted.intent, .restoreAdapter)
        XCTAssertTrue(interrupted.lowBattery.thermalConflict)
        XCTAssertEqual(RecoveryRequest(decision: interrupted)?.inhibitCharging, true)
    }
    let request = RecoveryRequest(operation: .restoreAdapter)
    func step(_ memory: RecoveryMemory = .init(), _ now: Double,
              request: RecoveryRequest? = RecoveryRequest(operation: .restoreAdapter),
              feedback: RecoveryFeedback? = nil) -> RecoveryDecision {
        RecoveryController.advance(request: request, memory: memory, now: now,
                                   feedback: feedback, simulationAllowed: true)
    }
    func testFiniteRetryAndBackoff() {
        var d = step(.init(), 0)
        XCTAssertEqual(d.dispatch?.number, 1)
        XCTAssertEqual(d.nextMemory.deadline, 5)
        d = step(d.nextMemory, 4)
        XCTAssertNil(d.dispatch)
        d = step(d.nextMemory, 5)
        XCTAssertEqual(d.nextMemory.retryAt, 7)
        XCTAssertNil(d.dispatch)
        d = step(d.nextMemory, 6)
        XCTAssertEqual(d.reason, .backingOff)
        d = step(d.nextMemory, 7)
        XCTAssertEqual(d.dispatch?.number, 2)
        d = step(d.nextMemory, 12)
        XCTAssertEqual(d.nextMemory.retryAt, 16)
        d = step(d.nextMemory, 16)
        XCTAssertEqual(d.dispatch?.number, 3)
        d = step(d.nextMemory, 21)
        XCTAssertEqual(d.reason, .exhausted)
        XCTAssertEqual(d.nextMemory.status, .fault)
        XCTAssertEqual(step(d.nextMemory, 100).reason, .faultLatched)
        XCTAssertNil(step(d.nextMemory, 100).dispatch)
        XCTAssertFalse(d.executionAuthorized)
    }
    func testAcknowledgementMustMatchAndBeTimely() {
        let first = step(.init(), 0)
        let wrong = step(first.nextMemory, 1, feedback: .init(attemptID: 999, operation: .restoreAdapter, outcome: .confirmed))
        XCTAssertEqual(wrong.reason, .waiting)
        let wrongOperation = step(wrong.nextMemory, 2, feedback: .init(attemptID: 1, operation: .restoreSystem, outcome: .confirmed))
        XCTAssertEqual(wrongOperation.reason, .waiting)
        let late = step(wrongOperation.nextMemory, 5, feedback: .init(attemptID: 1, operation: .restoreAdapter, outcome: .confirmed))
        XCTAssertEqual(late.reason, .retryScheduled)
        let retry = step(late.nextMemory, 7)
        let stale = step(retry.nextMemory, 8, feedback: .init(attemptID: 1, operation: .restoreAdapter, outcome: .confirmed))
        XCTAssertEqual(stale.reason, .waiting)
        let done = step(stale.nextMemory, 9, feedback: .init(attemptID: 2, operation: .restoreAdapter, outcome: .confirmed))
        XCTAssertEqual(done.nextMemory.status, .completed)
        XCTAssertEqual(step(done.nextMemory, 10).reason, .alreadyCompleted)
        let idle = step(done.nextMemory, 11, request: nil)
        XCTAssertEqual(idle.nextMemory.status, .idle)
        XCTAssertEqual(step(idle.nextMemory, 12).dispatch?.id, 3)
    }
    func testExplicitFailureAndStickyThermalConstraint() {
        let d = step(.init(), 0)
        let hot = RecoveryRequest(operation: .restoreAdapter, inhibitCharging: true)
        let failed = step(d.nextMemory, 1, request: hot,
                          feedback: .init(attemptID: 1, operation: .restoreAdapter, outcome: .failed))
        XCTAssertEqual(failed.nextMemory.retryAt, 3)
        let next = step(failed.nextMemory, 3)
        XCTAssertEqual(next.dispatch?.inhibitCharging, true)
        XCTAssertTrue(next.nextMemory.inhibitCharging)
    }
    func testInvalidClockAndConflictingOperationFault() {
        let d = step(.init(), 10)
        XCTAssertEqual(step(d.nextMemory, 9).reason, .invalidClock)
        XCTAssertEqual(step(.init(), .nan).nextMemory.status, .fault)
        XCTAssertEqual(step(d.nextMemory, 11, request: .init(operation: .restoreSystem)).reason, .conflictingRequest)
        XCTAssertNil(step(d.nextMemory, 11, request: .init(operation: .restoreSystem)).dispatch)
    }
    func testDefaultNoSimulationAndExplicitSystemRestore() {
        let denied = RecoveryController.advance(request: request, now: 0)
        XCTAssertEqual(denied.reason, .simulationUnavailable)
        XCTAssertNil(denied.dispatch)
        let system = step(.init(), 0, request: .init(operation: .restoreSystem, inhibitCharging: true))
        XCTAssertEqual(system.dispatch?.operation, .restoreSystem)
        XCTAssertTrue(system.nextMemory.inhibitCharging)
        XCTAssertFalse(system.executionAuthorized)
        let interrupted = RecoveryController.advance(request: nil, memory: system.nextMemory, now: 1)
        XCTAssertEqual(interrupted.nextMemory.status, .fault)
        XCTAssertNil(interrupted.dispatch)
    }
    func testMissingRequestDoesNotSilentlyCancelInFlight() {
        let first = step(.init(), 0)
        let pending = step(first.nextMemory, 1, request: nil)
        XCTAssertEqual(pending.reason, .waiting)
        XCTAssertEqual(pending.nextMemory.operation, .restoreAdapter)
        XCTAssertNil(pending.dispatch)
    }
}

import Foundation
import XCTest
import ChargeGuardCore

final class SafetyCoordinatorTests: XCTestCase {
    func sample(_ soc: Double = 95, at: Double = 0, generation: Int = 0,
                power: PowerSource = .adapter, connection: AdapterConnection = .connected,
                source: ReadingSource = .mock, enabled: Bool = true,
                thermal: ThermalSettings = .defaults(), temperature: Double? = nil,
                charging: Bool = false) -> SleepSample {
        let settings = PolicySettings(enabled: enabled, limits: PolicySettings.defaults().limits,
                                     aboveLimitMode: .discharge, thermal: thermal)
        let snapshot = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: at), source: source,
            presence: .present, powerSource: power, chargePercent: soc,
            isCharging: charging, adapterConnection: connection)
        return .init(input: .init(settings: settings, freshness: .fresh, snapshot: snapshot,
            thermalSample: temperature.map { ThermalSample(celsius: $0, acquiredAt: at) }),
            generation: generation, acquiredAt: at)
    }
    func step(_ event: SafetyEvent, _ now: Double, _ memory: SafetyMemory = .init(),
              sample: SleepSample? = nil, feedback: RecoveryFeedback? = nil) -> SafetyDecision {
        let d = SafetyCoordinator.advance(event, sample: sample, memory: memory, now: now,
                                          feedback: feedback, simulationAllowed: true)
        XCTAssertFalse(d.executionAuthorized)
        return d
    }
    func startRecovery() -> SafetyDecision {
        let start = step(.sample, 0, sample: sample())
        XCTAssertEqual(start.intent, .forceDischarge)
        let restore = step(.sample, 1, start.nextMemory, sample: sample(80, at: 1, power: .battery))
        XCTAssertEqual(restore.intent, .restoreAdapter)
        XCTAssertEqual(restore.recoveryAttempt?.id, 1)
        return restore
    }
    func ack(_ id: Int = 1) -> RecoveryFeedback {
        .init(attemptID: id, operation: .restoreAdapter, outcome: .confirmed)
    }

    func testSimulationMustBeExplicitAndRealSourceFaults() {
        let denied = SafetyCoordinator.advance(.sample, sample: sample(), now: 0)
        XCTAssertEqual(denied.reason, .simulationDisabled)
        XCTAssertEqual(denied.intent, .none)
        let real = step(.sample, 0, sample: sample(source: .ioPowerSources))
        XCTAssertEqual(real.reason, .foreignSource)
        XCTAssertNil(real.recoveryAttempt)
        XCTAssertEqual(step(.sample, 1, real.nextMemory, sample: sample(at: 1)).reason, .faultLatched)
    }
    func testObservationAloneCannotCompleteRecovery() {
        let restore = startRecovery()
        let observed = step(.sample, 2, restore.nextMemory, sample: sample(79, at: 2))
        XCTAssertEqual(observed.status, .recovering)
        XCTAssertEqual(observed.intent, .none)
        XCTAssertEqual(observed.nextMemory.sleep.policyMemory.latch, .restoringAdapter)
        XCTAssertNil(observed.recoveryAttempt)
    }
    func testAckRequiresNewObservationAndSuppressesOrdinaryIntent() {
        let restore = startRecovery()
        let confirmed = step(.sample, 2, restore.nextMemory, sample: sample(79, at: 2), feedback: ack())
        XCTAssertEqual(confirmed.status, .awaitingObservation)
        let duplicate = step(.sample, 3, confirmed.nextMemory, sample: sample(79, at: 2))
        XCTAssertEqual(duplicate.status, .awaitingObservation)
        let wrong = step(.sample, 4, duplicate.nextMemory, sample: sample(79, at: 4, power: .battery))
        XCTAssertEqual(wrong.status, .awaitingObservation)
        let verified = step(.sample, 5, wrong.nextMemory, sample: sample(79, at: 5))
        XCTAssertEqual(verified.reason, .recoveryVerified)
        XCTAssertEqual(verified.intent, .none)
        XCTAssertEqual(verified.nextMemory.recovery.status, .idle)
        XCTAssertEqual(step(.sample, 6, verified.nextMemory, sample: sample(25, at: 6)).intent, .allowCharging)
    }
    func testRetryExhaustionBlocksLaterOrdinaryPolicy() {
        var d = startRecovery()
        for t in [6.0, 8, 13, 17, 22] { d = step(.tick, t, d.nextMemory) }
        XCTAssertEqual(d.reason, .recoveryFault)
        XCTAssertEqual(d.status, .fault)
        let later = step(.sample, 23, d.nextMemory, sample: sample(10, at: 23))
        XCTAssertEqual(later.reason, .faultLatched)
        XCTAssertEqual(later.intent, .none)
    }
    func testObservationTimeoutLocksFault() {
        let restore = startRecovery()
        let confirmed = step(.tick, 2, restore.nextMemory, feedback: ack())
        let timeout = step(.sample, 12, confirmed.nextMemory, sample: sample(79, at: 12))
        XCTAssertEqual(timeout.reason, .observationTimeout)
        XCTAssertEqual(timeout.intent, .none)
    }
    func testNoDispatchDuringSleepAndOldFeedbackInvalidated() {
        let restore = startRecovery()
        let asleep = step(.didSleep, 2, restore.nextMemory, feedback: ack())
        XCTAssertEqual(asleep.reason, .recoveryInterruptedBySleep)
        XCTAssertNil(asleep.recoveryAttempt)
        let tick = step(.tick, 5, asleep.nextMemory, feedback: ack())
        XCTAssertNil(tick.recoveryAttempt)
        let wake = step(.didWake, 6, tick.nextMemory)
        XCTAssertNil(wake.recoveryAttempt)
        let stale = step(.sample, 7, wake.nextMemory, sample: sample(79, at: 7))
        XCTAssertNil(stale.recoveryAttempt)
        let current = step(.sample, 8, stale.nextMemory, sample: sample(79, at: 8, generation: 1), feedback: ack())
        XCTAssertEqual(current.recoveryAttempt?.id, 2)
        XCTAssertEqual(current.status, .recovering)
        XCTAssertNil(current.nextMemory.confirmedAt)
    }
    func testThermalConstraintIncludedInRestore() throws {
        let thermal = try ThermalSettings(enabled: true)
        let start = step(.sample, 0, sample: sample(thermal: thermal, temperature: 35))
        let hot = step(.sample, 1, start.nextMemory,
            sample: sample(94, at: 1, power: .battery, thermal: thermal, temperature: 41))
        XCTAssertEqual(hot.intent, .restoreAdapter)
        XCTAssertEqual(hot.recoveryAttempt?.inhibitCharging, true)
        XCTAssertTrue(hot.inhibitCharging)
    }
    func testThermalEscalationAfterDispatchFailsClosed() throws {
        let thermal = try ThermalSettings(enabled: true)
        let start = step(.sample, 0, sample: sample(thermal: thermal, temperature: 35))
        let restore = step(.sample, 1, start.nextMemory,
            sample: sample(80, at: 1, power: .battery, thermal: thermal, temperature: 35))
        XCTAssertEqual(restore.recoveryAttempt?.inhibitCharging, false)
        let hot = step(.sample, 2, restore.nextMemory,
            sample: sample(79, at: 2, thermal: thermal, temperature: 41), feedback: ack())
        XCTAssertEqual(hot.reason, .thermalConstraintEscalated)
        XCTAssertEqual(hot.intent, .none)
        XCTAssertTrue(hot.inhibitCharging)
    }
    func testPrepareNeverStartsDischargeAndCriticalThermalHoldWins() throws {
        let thermal = try ThermalSettings(enabled: true)
        let prepare = step(.prepare, 0, sample: sample(95))
        XCTAssertEqual(prepare.intent, .inhibitCharging)
        let hot = step(.sample, 0, sample: sample(10, thermal: thermal, temperature: 41))
        XCTAssertEqual(hot.intent, .inhibitCharging)
        XCTAssertTrue(hot.inhibitCharging)
    }
    func testThermalRecoveryRequiresNonChargingReadback() throws {
        let thermal = try ThermalSettings(enabled: true)
        let start = step(.sample, 0, sample: sample(thermal: thermal, temperature: 35))
        let restore = step(.sample, 1, start.nextMemory,
            sample: sample(94, at: 1, power: .battery, thermal: thermal, temperature: 41))
        let confirmed = step(.tick, 2, restore.nextMemory, feedback: ack())
        XCTAssertEqual(confirmed.status, .awaitingObservation)
        let stillCharging = step(.sample, 3, confirmed.nextMemory,
            sample: sample(94, at: 3, thermal: thermal, temperature: 41, charging: true))
        XCTAssertEqual(stillCharging.status, .awaitingObservation)
        XCTAssertTrue(stillCharging.inhibitCharging)
        let stopped = step(.sample, 4, stillCharging.nextMemory,
            sample: sample(94, at: 4, thermal: thermal, temperature: 41))
        XCTAssertEqual(stopped.reason, .recoveryVerified)
        XCTAssertEqual(stopped.intent, .none)
    }
    func testIdleTickDuringSleepIsSuspended() {
        let asleep = step(.didSleep, 0)
        let tick = step(.tick, 1, asleep.nextMemory)
        XCTAssertEqual(tick.status, .suspended)
        XCTAssertEqual(tick.intent, .none)
        XCTAssertNil(tick.recoveryAttempt)
    }
    func testInvalidChargePercentCannotCompleteRecovery() {
        for soc in [Double.nan, Double.infinity, -1, 101] {
            let restore = startRecovery()
            let confirmed = step(.tick, 2, restore.nextMemory, feedback: ack())
            let invalid = step(.sample, 3, confirmed.nextMemory, sample: sample(soc, at: 3))
            XCTAssertEqual(invalid.status, .awaitingObservation)
            XCTAssertEqual(invalid.intent, .none)
            XCTAssertEqual(invalid.nextMemory.sleep.policyMemory.latch, .restoringAdapter)
        }
    }
    func testClockFaultAndDecisionTrace() throws {
        let start = step(.sample, 10, sample: sample(at: 10))
        let fault = step(.tick, 9, start.nextMemory)
        XCTAssertEqual(fault.reason, .invalidClock)
        let data = try JSONEncoder().encode(start)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["executionAuthorized"] as? Bool, false)
        let trace = try XCTUnwrap(json["trace"] as? [String: Any])
        XCTAssertEqual(trace["proposedIntent"] as? String, "forceDischarge")
    }
}

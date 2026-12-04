import Foundation
import XCTest
import ChargeGuardCore

final class SleepPolicyTests: XCTestCase {
    func sample(_ soc: Double = 60, generation: Int = 0, at: Double = 0,
                mode: SleepChargingMode = .maintain, discharge: Bool = false,
                enabled: Bool = true, source: ReadingSource = .mock,
                power: PowerSource = .adapter, connection: AdapterConnection = .connected,
                thermal: ThermalSettings = .defaults(), temperature: Double? = nil,
                temperatureAt: Double? = nil, freshness: Freshness = .fresh) -> SleepSample {
        let settings = PolicySettings(enabled: enabled, limits: PolicySettings.defaults().limits,
            aboveLimitMode: discharge ? .discharge : .maintain, sleepChargingMode: mode, thermal: thermal)
        let snapshot = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: at), source: source,
            presence: .present, powerSource: power, chargePercent: soc, isCharging: power == .adapter,
            adapterConnection: connection)
        let input = PolicyInput(settings: settings, freshness: freshness, snapshot: snapshot,
            thermalSample: temperature.map { ThermalSample(celsius: $0, acquiredAt: temperatureAt ?? at) })
        return SleepSample(input: input, generation: generation, acquiredAt: at)
    }

    func testMaintainAndStopModes() {
        let maintain = SleepPolicy.advance(.prepare, sample: sample(), now: 0)
        XCTAssertEqual(maintain.reason, .sleepMaintain)
        XCTAssertEqual(maintain.intent, .none)
        XCTAssertEqual(maintain.nextMemory.phase, .preparing)
        let stop = SleepPolicy.advance(.prepare, sample: sample(mode: .inhibitCharging), now: 0)
        XCTAssertEqual(stop.reason, .sleepInhibitCharging)
        XCTAssertEqual(stop.intent, .inhibitCharging)
        XCTAssertFalse(stop.executionAuthorized)
    }
    func testUpperLimitOverridesMaintainAndDischarge() {
        for soc in [80.0, 95] {
            let d = SleepPolicy.advance(.prepare, sample: sample(soc, discharge: true), now: 0)
            XCTAssertEqual(d.reason, .sleepUpperLimit)
            XCTAssertEqual(d.intent, .inhibitCharging)
        }
    }
    func testCriticalAndThermalPriority() throws {
        let low = SleepPolicy.advance(.prepare, sample: sample(10, mode: .inhibitCharging), now: 0)
        XCTAssertEqual(low.reason, .sleepCriticalBattery)
        XCTAssertEqual(low.intent, .allowCharging)
        let thermal = try ThermalSettings(enabled: true)
        let hot = SleepPolicy.advance(.prepare, sample: sample(10, mode: .inhibitCharging,
            thermal: thermal, temperature: 40), now: 0)
        XCTAssertEqual(hot.reason, .sleepThermalProtection)
        XCTAssertEqual(hot.intent, .inhibitCharging)
        XCTAssertTrue(hot.thermalInhibitRequired)
    }
    func testDischargeCancelledAndPendingRestorationSurvivesSleep() {
        let start = SleepPolicy.advance(.sample, sample: sample(95, discharge: true), now: 0)
        XCTAssertEqual(start.intent, .forceDischarge)
        let prep = SleepPolicy.advance(.prepare, sample: sample(94, at: 1, discharge: true, power: .battery),
                                      memory: start.nextMemory, now: 1)
        XCTAssertEqual(prep.intent, .restoreAdapter)
        let asleep = SleepPolicy.advance(.didSleep, memory: prep.nextMemory, now: 2)
        XCTAssertEqual(asleep.intent, .none)
        XCTAssertEqual(asleep.nextMemory.policyMemory.latch, .restoringAdapter)
        let wake = SleepPolicy.advance(.didWake, memory: asleep.nextMemory, now: 100)
        XCTAssertEqual(wake.intent, .none)
        let observed = SleepPolicy.advance(.sample, sample: sample(93, generation: 1, at: 101,
            discharge: true, power: .battery), memory: wake.nextMemory, now: 101)
        XCTAssertEqual(observed.intent, .restoreAdapter)
        XCTAssertFalse(observed.executionAuthorized)
    }
    func testWakeRejectsOldGenerationAndPreWakeTimestamp() {
        let d = SleepPolicy.advance(.didSleep, now: 1)
        let wake = SleepPolicy.advance(.didWake, memory: d.nextMemory, now: 100)
        XCTAssertEqual(wake.nextMemory.phase, .awaitingFreshSample)
        XCTAssertEqual(wake.nextMemory.generation, 1)
        for invalid in [sample(at: 101), sample(generation: 1, at: 99),
                        sample(generation: 1, at: 102, freshness: .stale),
                        sample(generation: 1, at: 103)] {
            let rejected = SleepPolicy.advance(.sample, sample: invalid, memory: wake.nextMemory, now: 102)
            XCTAssertEqual(rejected.intent, .none)
            XCTAssertEqual(rejected.nextMemory.phase, .awaitingFreshSample)
        }
        let fresh = SleepPolicy.advance(.sample, sample: sample(25, generation: 1, at: 102),
                                       memory: wake.nextMemory, now: 102)
        XCTAssertEqual(fresh.nextMemory.phase, .awake)
        XCTAssertEqual(fresh.intent, .allowCharging)
    }
    func testPreWakeThermalSampleCannotReleaseHold() throws {
        let thermal = try ThermalSettings(enabled: true)
        let before = SleepPolicy.advance(.sample, sample: sample(60, thermal: thermal, temperature: 40), now: 0)
        let wake = SleepPolicy.advance(.didWake, memory: before.nextMemory, now: 100)
        let after = SleepPolicy.advance(.sample, sample: sample(60, generation: 1, at: 101,
            thermal: thermal, temperature: 35, temperatureAt: 99), memory: wake.nextMemory, now: 101)
        XCTAssertEqual(after.policyDecision?.thermal.status, .unavailable)
        XCTAssertEqual(after.intent, .inhibitCharging)
        XCTAssertNil(after.nextMemory.policyMemory.thermal.coolingSince)
    }
    func testMissedSleepEventAndDuplicateWake() {
        let start = SleepPolicy.advance(.sample, sample: sample(80), now: 0)
        XCTAssertEqual(start.nextMemory.policyMemory.latch, .holding)
        let wake = SleepPolicy.advance(.didWake, memory: start.nextMemory, now: 10)
        XCTAssertNil(wake.nextMemory.policyMemory.latch)
        let duplicate = SleepPolicy.advance(.didWake, memory: wake.nextMemory, now: 11)
        XCTAssertEqual(duplicate.reason, .duplicateEvent)
        XCTAssertEqual(duplicate.nextMemory.generation, 1)
        XCTAssertEqual(duplicate.nextMemory.wakeAt, 10)
    }
    func testSamplesDuringSleepAndPreparingNeverProduceIntent() {
        let prep = SleepPolicy.advance(.prepare, sample: sample(), now: 0)
        let duringPrep = SleepPolicy.advance(.sample, sample: sample(95, at: 1, discharge: true),
                                           memory: prep.nextMemory, now: 1)
        XCTAssertEqual(duringPrep.intent, .none)
        let asleep = SleepPolicy.advance(.didSleep, memory: duringPrep.nextMemory, now: 2)
        let duringSleep = SleepPolicy.advance(.sample, sample: sample(95, at: 3, discharge: true),
                                            memory: asleep.nextMemory, now: 3)
        XCTAssertEqual(duringSleep.intent, .none)
        XCTAssertEqual(duringSleep.nextMemory.phase, .asleep)
    }
    func testNoControlForDisabledRealUnknownOrStale() {
        for value in [sample(enabled: false), sample(source: .ioPowerSources),
                      sample(connection: .unknown), sample(power: .battery, connection: .disconnected),
                      sample(freshness: .stale)] {
            let d = SleepPolicy.advance(.prepare, sample: value, now: 0)
            XCTAssertEqual(d.intent, .none)
            XCTAssertFalse(d.executionAuthorized)
        }
    }
    func testInvalidClockLatchesFaultAndStaleAcquisitionRejected() {
        let start = SleepPolicy.advance(.sample, sample: sample(), now: 10)
        let backwards = SleepPolicy.advance(.didWake, memory: start.nextMemory, now: 9)
        XCTAssertEqual(backwards.nextMemory.phase, .clockFault)
        XCTAssertEqual(backwards.intent, .none)
        XCTAssertEqual(SleepPolicy.advance(.sample, sample: sample(at: 11),
            memory: backwards.nextMemory, now: 11).reason, .faultLatched)
        XCTAssertEqual(SleepPolicy.advance(.sample, sample: sample(), now: 61).reason, .invalidSample)
    }
    func testRejectedSampleDoesNotEraseAcquisitionWatermark() {
        let current = SleepPolicy.advance(.sample, sample: sample(at: 20), now: 20)
        let rejected = SleepPolicy.advance(.sample, sample: sample(at: 19),
                                           memory: current.nextMemory, now: 21)
        XCTAssertEqual(rejected.reason, .invalidSample)
        XCTAssertEqual(rejected.nextMemory.lastSampleAt, 20)
        let older = SleepPolicy.advance(.sample, sample: sample(at: 18),
                                        memory: rejected.nextMemory, now: 22)
        XCTAssertEqual(older.reason, .invalidSample)
        XCTAssertEqual(older.intent, .none)
        let fresh = SleepPolicy.advance(.sample, sample: sample(at: 23),
                                        memory: older.nextMemory, now: 23)
        XCTAssertEqual(fresh.reason, .normalEvaluation)
    }
    func testRealSourceClearsSimulatedOwnership() {
        let start = SleepPolicy.advance(.sample, sample: sample(95, discharge: true), now: 0)
        let real = SleepPolicy.advance(.prepare, sample: sample(95, at: 1, source: .ioPowerSources),
                                      memory: start.nextMemory, now: 1)
        XCTAssertEqual(real.intent, .none)
        XCTAssertNil(real.nextMemory.policyMemory.latch)
        XCTAssertFalse(real.executionAuthorized)
    }
}

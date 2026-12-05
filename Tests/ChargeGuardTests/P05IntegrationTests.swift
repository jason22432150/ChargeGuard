import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHardware
import ChargeGuardHelperCore

final class P05IntegrationTests: XCTestCase {
    let id = UUID()
    let wall = Date(timeIntervalSince1970: 1_735_775_990)
    func battery(_ soc: Double = 80, temp: Double? = 36,
                 source: ReadingSource = .ioPowerSources, presence: BatteryPresence = .present,
                 power: PowerSource = .adapter, charging: Bool = false) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: presence,
              powerSource: power, chargePercent: soc, isCharging: charging,
              details: .init(sampledAt: Date(timeIntervalSince1970: 1),
                  temperature: temp.map { .init(value: $0, unit: "C", source: "AppleSmartBattery.Temperature") }),
              adapterConnection: .connected)
    }
    func update(_ reason: MonitorReason, _ sequence: Int, _ generation: Int, _ time: Double,
                _ value: BatterySnapshot?) -> MonitorUpdate {
        .init(reason: reason, freshness: value == nil ? .stale : .fresh, snapshot: value,
              stamp: .init(sessionID: id, generation: generation, sequence: sequence,
                           acquiredAt: reason == .sleep ? nil : time, emittedAt: time))
    }
    func assertNoAuthority(_ r: ReadOnlyPresentation) {
        XCTAssertFalse(r.executionAuthorized)
        XCTAssertFalse(r.physicalControlAvailable)
        XCTAssertFalse(r.temperaturePhysicallyVerified)
        XCTAssertFalse(r.notificationDeliveryAvailable)
        XCTAssertFalse(r.nativeLEDControlAvailable)
    }
    func testPresentationExpiresWithoutNewMonitorEvent() throws {
        let s = try ReadOnlyPresentationSession()
        XCTAssertEqual(s.presentation(now: 0).phase, .waiting)
        let first = s.consume(update(.startup, 1, 0, 0, battery()))
        XCTAssertEqual(first.phase, .observed)
        XCTAssertEqual(first.chargePercent, 80)
        XCTAssertEqual(first.temperatureCandidateCelsius, 36)
        XCTAssertEqual(s.presentation(now: 59).temperatureObservedAge, 59)
        let stale = s.presentation(now: 60)
        XCTAssertEqual(stale.phase, .stale)
        XCTAssertNil(stale.chargePercent)
        XCTAssertNil(stale.temperatureCandidateCelsius)
        assertNoAuthority(stale)
    }
    func testTemperatureAgeIndependentOfNewBatteryObservation() throws {
        let s = try ReadOnlyPresentationSession()
        _ = s.consume(update(.startup, 1, 0, 0, battery()))
        let next = s.consume(update(.powerEvent, 2, 0, 5, battery(81, temp: 42)))
        XCTAssertEqual(next.chargePercent, 81)
        XCTAssertEqual(next.temperatureCandidateCelsius, 36)
        XCTAssertEqual(next.temperatureObservedAge, 5)
        let later = s.presentation(now: 60)
        XCTAssertEqual(later.chargePercent, 81)
        XCTAssertNil(later.temperatureCandidateCelsius)
        XCTAssertNil(later.temperatureObservedAge)
        assertNoAuthority(later)
    }
    func testSleepWakeAndStopClearPresentation() throws {
        let s = try ReadOnlyPresentationSession()
        _ = s.consume(update(.startup, 1, 0, 0, battery()))
        let sleep = s.consume(update(.sleep, 2, 1, 1, nil))
        XCTAssertEqual(sleep.phase, .sleeping)
        XCTAssertNil(sleep.chargePercent)
        let wake = s.consume(update(.wake, 3, 2, 100, battery(78, temp: nil)))
        XCTAssertEqual(wake.phase, .observed)
        XCTAssertEqual(wake.chargePercent, 78)
        XCTAssertNil(wake.temperatureCandidateCelsius)
        XCTAssertEqual(s.stop().phase, .stopped)
        let stopped = s.consume(update(.powerEvent, 4, 2, 101, battery()))
        XCTAssertEqual(stopped.phase, .stopped)
        XCTAssertNil(stopped.chargePercent)
        assertNoAuthority(stopped)
    }
    func testReplayMockAndClockFaultClearCachedValues() throws {
        for invalid in [update(.powerEvent, 1, 0, 1, battery()),
                        update(.powerEvent, 2, 0, 1, battery(source: .mock)),
                        update(.powerEvent, 2, 0, 0, battery())] {
            let s = try ReadOnlyPresentationSession()
            _ = s.consume(update(.startup, 1, 0, 0, battery()))
            _ = s.presentation(now: 1)
            let fault = s.consume(invalid)
            XCTAssertEqual(fault.phase, .fault)
            XCTAssertNil(fault.chargePercent)
            XCTAssertNil(fault.temperatureCandidateCelsius)
            XCTAssertEqual(s.consume(update(.powerEvent, 2, 0, 2, battery())).phase, .fault)
            assertNoAuthority(fault)
        }
    }
    func testAbsentUnknownAndContradictoryPowerAreNotChargingClaims() throws {
        let s = try ReadOnlyPresentationSession()
        let absent = s.consume(update(.startup, 1, 0, 0, battery(presence: .absent)))
        XCTAssertEqual(absent.phase, .noBattery)
        XCTAssertNil(absent.chargePercent)
        let unknown = s.consume(update(.powerEvent, 2, 0, 1, battery(presence: .unknown)))
        XCTAssertEqual(unknown.phase, .unavailable)
        let inconsistent = s.consume(update(.powerEvent, 3, 0, 10, battery(power: .battery, charging: true)))
        XCTAssertEqual(inconsistent.phase, .observed)
        XCTAssertNil(inconsistent.powerSource)
        XCTAssertNil(inconsistent.isCharging)
        assertNoAuthority(inconsistent)
    }

    #if os(macOS)
    func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func settings() throws -> PolicySettings {
        .init(enabled: true, limits: PolicySettings.defaults().limits, thermal: try .init(enabled: true))
    }
    func testMutedNotificationAndLEDPreferenceCannotOverrideVerifiedThermalHold() throws {
        let root = try fixture()
        let settings = try settings()
        let snapshot = battery(85, source: .mock, charging: true)
        let sample = ThermalSample(celsius: 42, acquiredAt: 0)
        let policy = PolicyEngine.evaluate(.init(settings: settings, freshness: .fresh, snapshot: snapshot,
            thermalSample: sample, monotonicNow: 0))
        let notifier = try NotificationCoordinator(simulationAllowed: true)
        try notifier.muteThermalToday(now: 0, wall: wall)
        let notices = notifier.evaluate(NotificationSignals.policy(policy), preferences: .init(enabled: true),
            now: 0, wall: wall)
        XCTAssertTrue(notices.activeEvents.contains(.chargingOverheat))
        XCTAssertEqual(notices.decisions.first?.disposition, .mutedToday)
        let led = MagSafePreview.evaluate(snapshot: snapshot, freshness: .fresh, settings: settings,
            mode: .greenAtOrAboveLimit, cable: .magSafe3, thermalHold: true, simulationAllowed: true)
        XCTAssertEqual(led.desiredLED, .systemManaged)
        let tx = try MockThermalChargingTransaction(directoryURL: root, snapshot: snapshot, settings: settings,
            now: 0, simulationAllowed: true)
        _ = try tx.beginSampling(now: 0)
        let ack = try tx.evaluate(sample: sample, now: 1)
        XCTAssertEqual(ack.transaction.record?.operation, .inhibitCharging)
        let verified = try tx.verify(now: 2)
        XCTAssertEqual(verified.phase, .verified)
        XCTAssertTrue(verified.transaction.thermalInhibitRequired)
        XCTAssertEqual(try OperationJournal(directoryURL: root).startup().record, verified.transaction.record)
        XCTAssertFalse(verified.executionAuthorized)
        XCTAssertFalse(notices.deliveryAuthorized)
        XCTAssertFalse(led.nativeWritePerformed)
    }
    func testSleepBoundaryWithUncertainCommandCannotBePresentedAsRecovery() throws {
        let root = try fixture()
        let settings = PolicySettings(enabled: true, limits: PolicySettings.defaults().limits,
            sleepChargingMode: .inhibitCharging)
        let snapshot = battery(85, source: .mock)
        let cycle = try MockSleepChargingCycle(directoryURL: root, snapshot: snapshot, settings: settings,
            now: 0, simulationAllowed: true)
        let ack = try cycle.prepare(now: 0)
        XCTAssertThrowsError(try cycle.didSleep(now: 1))
        let status = cycle.status()
        XCTAssertEqual(status.phase, .reviewRequired)
        XCTAssertNil(status.snapshot)
        XCTAssertEqual(try OperationJournal(directoryURL: root).startup().record, ack.record)
        let notices = try NotificationCoordinator(simulationAllowed: true).evaluate(
            [.controlReviewRequired], preferences: .init(enabled: true), now: 1, wall: wall)
        XCTAssertEqual(notices.activeEvents, [.controlReviewRequired])
        let led = MagSafePreview.evaluate(snapshot: snapshot, freshness: .fresh, settings: settings,
            mode: .greenAtOrAboveLimit, cable: .magSafe3, reviewRequired: true, simulationAllowed: true)
        XCTAssertEqual(led.desiredLED, .systemManaged)
        XCTAssertFalse(notices.deliveryAuthorized)
        XCTAssertFalse(status.executionAuthorized)
    }
    func testCooldownCompletionRequiresVerifiedTransactionEvenWithNotificationClockFault() throws {
        let root = try fixture()
        let c = try MockCooldownCycle(directoryURL: root, snapshot: battery(10, source: .mock, charging: true),
            settings: settings(), now: 0, simulationAllowed: true)
        let notifier = try NotificationCoordinator(simulationAllowed: true)
        _ = notifier.evaluate([.chargingOverheat], preferences: .init(enabled: true), now: 0, wall: wall)
        let fault = notifier.evaluate([.chargingOverheat], preferences: .init(enabled: true), now: 1,
                                      wall: wall.addingTimeInterval(-1))
        XCTAssertTrue(fault.clockFault)
        for t in stride(from: 0, through: 130, by: 10) {
            let now = Double(t)
            if t > 0 { try c.refreshFixtureEvidence(now: now) }
            XCTAssertTrue(try c.beginSampling(now: now))
            let ack = try c.evaluate(sample: .init(celsius: t == 0 ? 42 : 37, acquiredAt: now), now: now)
            XCTAssertEqual(ack.phase, .awaitingReadback)
            if t == 130 { XCTAssertEqual(ack.transaction.record?.operation, .allowCharging) }
            let done = try c.verify(now: now + 1)
            XCTAssertEqual(done.phase, t == 130 ? .completed : .holding)
        }
        let done = c.status()
        XCTAssertEqual(done.transaction.record?.phase, .verified)
        XCTAssertEqual(try OperationJournal(directoryURL: root).startup().record, done.transaction.record)
        // Explicit fixture signal only after verification; no automatic bridge.
        let notice = notifier.evaluate([.cooldownVerified], preferences: .init(enabled: true), now: 131, wall: wall)
        XCTAssertEqual(notice.decisions.first?.disposition, .invalidClock)
        XCTAssertFalse(notice.deliveryAuthorized)
        XCTAssertFalse(done.executionAuthorized)
    }
    #endif
}

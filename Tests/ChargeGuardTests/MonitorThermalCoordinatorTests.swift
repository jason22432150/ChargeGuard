import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardMonitoring

final class MonitorThermalCoordinatorTests: XCTestCase {
    let id = UUID()
    func battery(_ temp: Double? = 36, source: ReadingSource = .ioPowerSources) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: .present,
              details: .init(sampledAt: Date(timeIntervalSince1970: 1),
                  temperature: temp.map { .init(value: $0, unit: "C", source: "AppleSmartBattery.Temperature") }))
    }
    func update(_ reason: MonitorReason, _ sequence: Int, _ generation: Int, _ time: Double,
                value: BatterySnapshot?, acquired: Double? = nil, session: UUID? = nil) -> MonitorUpdate {
        .init(reason: reason, freshness: value == nil ? .stale : .fresh, snapshot: value,
              stamp: .init(sessionID: session ?? id, generation: generation, sequence: sequence,
                           acquiredAt: reason == .sleep ? nil : (acquired ?? time), emittedAt: time))
    }
    func testSleepAndWakeInvalidateAndReobserve() throws {
        let c = try MonitorThermalCoordinator()
        let first = try c.consume(update(.startup, 1, 0, 0, value: battery(36)))
        XCTAssertEqual(first.thermal.evidence?.candidateCelsius, 36)
        let asleep = try c.consume(update(.sleep, 2, 1, 1, value: nil))
        XCTAssertEqual(asleep.thermal.state, .sleeping)
        XCTAssertNil(asleep.thermal.evidence)
        XCTAssertNil(asleep.battery.snapshot)
        let wake = try c.consume(update(.wake, 3, 2, 2, value: battery(42)))
        XCTAssertEqual(wake.thermal.generation, 2)
        XCTAssertEqual(wake.thermal.evidence?.candidateCelsius, 42)
        XCTAssertEqual(wake.thermal.windowStartedAt, 2)
        XCTAssertFalse(wake.executionAuthorized)
        XCTAssertFalse(wake.physicalPolicyAvailable)
    }
    func testWakeWithoutSleepAndRepeatedWakeRequireNewObservation() throws {
        let c = try MonitorThermalCoordinator()
        _ = try c.consume(update(.startup, 1, 0, 0, value: battery()))
        let wake = try c.consume(update(.wake, 2, 1, 1, value: battery(40)))
        XCTAssertEqual(wake.thermal.evidence?.candidateCelsius, 40)
        let missing = try c.consume(update(.wake, 3, 2, 2, value: battery(nil)))
        XCTAssertEqual(missing.thermal.state, .unavailable)
        XCTAssertNil(missing.thermal.evidence?.candidateCelsius)
    }
    func testRateLimitAndMissingEvidenceDuringCadence() throws {
        let c = try MonitorThermalCoordinator()
        _ = try c.consume(update(.startup, 1, 0, 0, value: battery()))
        let limited = try c.consume(update(.powerEvent, 2, 0, 1, value: battery(40)))
        XCTAssertEqual(limited.thermal.windowStartedAt, 0)
        let missing = try c.consume(update(.reconciliation, 3, 0, 2, value: battery(nil)))
        XCTAssertEqual(missing.thermal.state, .unavailable)
        XCTAssertNil(missing.thermal.evidence)
        let next = try c.consume(update(.reconciliation, 4, 0, 10, value: battery(41)))
        XCTAssertEqual(next.thermal.evidence?.candidateCelsius, 41)
    }
    func testSlowWakeObservationDoesNotReuseOldEvidence() throws {
        let c = try MonitorThermalCoordinator()
        _ = try c.consume(update(.startup, 1, 0, 0, value: battery()))
        _ = try c.consume(update(.sleep, 2, 1, 1, value: nil))
        let result = try c.consume(update(.wake, 3, 2, 7, value: battery(36), acquired: 2))
        XCTAssertEqual(result.thermal.reason, .requestTimeout)
        XCTAssertNil(result.thermal.evidence)
    }
    func testDuplicateForeignSkippedAndOldEpochEventsLatchFault() throws {
        for invalid in [
            update(.powerEvent, 1, 0, 1, value: battery()),
            update(.powerEvent, 2, 0, 1, value: battery(), session: UUID()),
            update(.powerEvent, 3, 0, 1, value: battery()),
            update(.powerEvent, 2, 1, 1, value: battery()),
            update(.powerEvent, 2, 0, 0, value: battery(), acquired: -1)
        ] {
            let c = try MonitorThermalCoordinator()
            _ = try c.consume(update(.startup, 1, 0, 0, value: battery()))
            XCTAssertThrowsError(try c.consume(invalid))
            XCTAssertThrowsError(try c.consume(update(.powerEvent, 2, 0, 1, value: battery()))) {
                XCTAssertEqual($0 as? MonitorThermalError, .faultLatched)
            }
        }
    }
    func testPreWakeAcquisitionAndReadWhileSleepingRejected() throws {
        for invalid in [
            update(.reconciliation, 3, 1, 2, value: battery()),
            update(.wake, 3, 2, 2, value: battery(), acquired: 0)
        ] {
            let c = try MonitorThermalCoordinator()
            _ = try c.consume(update(.startup, 1, 0, 0, value: battery()))
            _ = try c.consume(update(.sleep, 2, 1, 1, value: nil))
            XCTAssertThrowsError(try c.consume(invalid))
        }
    }
    func testLegacyUnstampedAndMockTemperatureNotPromoted() throws {
        let c = try MonitorThermalCoordinator()
        XCTAssertThrowsError(try c.consume(.init(reason: .startup, freshness: .fresh, snapshot: battery())))
        let fresh = try MonitorThermalCoordinator()
        let r = try fresh.consume(update(.startup, 1, 0, 0, value: battery(source: .mock)))
        XCTAssertEqual(r.thermal.state, .unavailable)
        XCTAssertEqual(r.thermal.evidence?.status, .invalidProvenance)
        XCTAssertFalse(r.thermal.physicalPolicyAvailable)
    }
    final class Reader: BatteryReading {
        var reads = 0
        let value: BatterySnapshot
        init(_ value: BatterySnapshot) { self.value = value }
        func snapshot() -> BatterySnapshot { reads += 1; return value }
    }
    func testExistingMonitorSharesSingleReadAndCancelsSleepWork() throws {
        XCTAssertTrue(Thread.isMainThread)
        let reader = Reader(battery())
        let config = try XCTUnwrap(MonitoringConfiguration(interval: 30, debounce: 0.01))
        let monitor = BatteryMonitor(reader: reader, configuration: config, observeSystem: false)
        defer { monitor.stop() }
        let c = try MonitorThermalCoordinator()
        var reports: [MonitorThermalReport] = []
        XCTAssertTrue(monitor.start { update in
            do { reports.append(try c.consume(update)) }
            catch { XCTFail("Unexpected stream error: \(error)") }
        })
        XCTAssertEqual(reader.reads, 1)
        monitor.powerChanged()
        monitor.prepareForSleep()
        monitor.prepareForSleep()
        monitor.powerChanged()
        XCTAssertEqual(reader.reads, 1)
        XCTAssertEqual(reports.last?.thermal.state, .sleeping)
        monitor.resumeFromSleep()
        XCTAssertEqual(reader.reads, 2)
        XCTAssertEqual(reports.map { $0.battery.reason }, [.startup, .sleep, .wake])
        XCTAssertEqual(reports.map { $0.battery.stamp?.sequence }, [1, 2, 3])
        XCTAssertEqual(reports.last?.thermal.evidence?.candidateCelsius, 36)
        monitor.stop()
        let next = try MonitorThermalCoordinator()
        XCTAssertTrue(monitor.start { update in
            do {
                let restarted = try next.consume(update)
                XCTAssertEqual(restarted.battery.reason, .startup)
                XCTAssertEqual(restarted.thermal.generation, 0)
                XCTAssertEqual(restarted.thermal.evidence?.candidateCelsius, 36)
            } catch {
                XCTFail("Restarted monitor stream failed: \(error)")
            }
            XCTAssertNotEqual(update.stamp?.sessionID, reports.first?.battery.stamp?.sessionID)
        })
    }
}

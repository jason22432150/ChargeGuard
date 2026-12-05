#if os(macOS)
import Foundation
import Combine
import XCTest
import ChargeGuardCore
@testable import ChargeGuardMonitoring

final class BatteryPresentationModelTests: XCTestCase {
    final class Driver: PresentationMonitor {
        var starts = 0
        var stops = 0
        var acceptStart = true
        var handler: ((MonitorUpdate) -> Void)?
        var initial: MonitorUpdate?
        func start(_ handler: @escaping (MonitorUpdate) -> Void) -> Bool {
            starts += 1
            guard acceptStart else { return false }
            self.handler = handler
            if let initial { handler(initial) }
            return true
        }
        func stop() { stops += 1; handler = nil }
        func emit(_ value: MonitorUpdate) { handler?(value) }
    }
    final class Clock {
        var now: TimeInterval = 0
    }
    func battery(_ soc: Double = 80, temperature: Double? = 36,
                 source: ReadingSource = .ioPowerSources, presence: BatteryPresence = .present) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: presence,
              powerSource: .adapter, chargePercent: soc, isCharging: false,
              details: .init(sampledAt: Date(timeIntervalSince1970: 1),
                 temperature: temperature.map { .init(value: $0, unit: "C", source: "AppleSmartBattery.Temperature") }))
    }
    func update(_ id: UUID, _ reason: MonitorReason, _ sequence: Int, _ generation: Int,
                _ time: TimeInterval, _ snapshot: BatterySnapshot?) -> MonitorUpdate {
        .init(reason: reason, freshness: snapshot == nil ? .stale : .fresh, snapshot: snapshot,
              stamp: .init(sessionID: id, generation: generation, sequence: sequence,
                acquiredAt: reason == .sleep ? nil : time, emittedAt: time))
    }
    func make(_ driver: Driver, _ clock: Clock) -> BatteryPresentationModel {
        XCTAssertTrue(Thread.isMainThread)
        return BatteryPresentationModel(monitor: driver, clock: { clock.now })
    }
    func testStartUsesSingleStreamAndStopIsIdempotent() throws {
        let d = Driver(), c = Clock(), id = UUID()
        d.initial = update(id, .startup, 1, 0, 0, battery())
        let m = make(d, c)
        defer { m.stop() }
        XCTAssertEqual(m.lifecycle, .idle)
        XCTAssertTrue(m.start())
        XCTAssertEqual(m.presentation?.chargePercent, 80)
        XCTAssertEqual(m.presentation?.temperatureCandidateCelsius, 36)
        XCTAssertEqual(m.expiryDeadline, 60)
        XCTAssertEqual(m.presentation?.physicalControlAvailable, false)
        XCTAssertFalse(m.start())
        XCTAssertEqual(d.starts, 1)
        m.stop()
        XCTAssertEqual(m.lifecycle, .stopped)
        XCTAssertEqual(m.presentation?.phase, .stopped)
        XCTAssertNil(m.expiryDeadline)
        m.stop()
        XCTAssertEqual(m.presentation?.phase, .stopped)
        XCTAssertEqual(d.stops, 1)
    }
    func testRefreshExpiresTemperatureSeparatelyWithoutNewSensorRead() throws {
        let d = Driver(), c = Clock(), id = UUID()
        d.initial = update(id, .startup, 1, 0, 0, battery())
        let m = make(d, c)
        defer { m.stop() }
        XCTAssertTrue(m.start())
        c.now = 5
        d.emit(update(id, .powerEvent, 2, 0, 5, battery(81, temperature: 42)))
        XCTAssertEqual(m.expiryDeadline, 60)
        c.now = 60
        m.refresh()
        XCTAssertEqual(m.presentation?.chargePercent, 81)
        XCTAssertNil(m.presentation?.temperatureCandidateCelsius)
        XCTAssertEqual(m.expiryDeadline, 65)
        c.now = 65
        m.refresh()
        XCTAssertEqual(m.presentation?.phase, .stale)
        XCTAssertNil(m.presentation?.chargePercent)
        XCTAssertNil(m.expiryDeadline)
        XCTAssertEqual(d.starts, 1)
    }
    func testSynchronousSubscriberWorkDoesNotExtendExpiry() throws {
        let d = Driver(), c = Clock(), id = UUID()
        d.initial = update(id, .startup, 1, 0, 0, battery())
        let m = make(d, c)
        defer { m.stop() }
        let subscription = m.$presentation.sink { value in
            if value?.phase == .observed { c.now += 2 }
        }
        defer { subscription.cancel() }
        XCTAssertTrue(m.start())
        XCTAssertEqual(c.now, 2)
        XCTAssertEqual(m.expiryDeadline, 60)
        c.now = 60
        m.refresh()
        XCTAssertEqual(m.presentation?.phase, .stale)
        XCTAssertNil(m.expiryDeadline)
        XCTAssertEqual(d.starts, 1)
    }
    func testSleepCancelsDisplayDeadlineAndWakeUsesNewObservation() throws {
        let d = Driver(), c = Clock(), id = UUID()
        d.initial = update(id, .startup, 1, 0, 0, battery())
        let m = make(d, c)
        defer { m.stop() }
        XCTAssertTrue(m.start())
        c.now = 1
        d.emit(update(id, .sleep, 2, 1, 1, nil))
        XCTAssertEqual(m.presentation?.phase, .sleeping)
        XCTAssertNil(m.presentation?.chargePercent)
        XCTAssertNil(m.expiryDeadline)
        c.now = 100
        m.refresh()
        XCTAssertEqual(m.presentation?.phase, .sleeping)
        d.emit(update(id, .wake, 3, 2, 100, battery(78, temperature: nil)))
        XCTAssertEqual(m.presentation?.chargePercent, 78)
        XCTAssertNil(m.presentation?.temperatureCandidateCelsius)
        XCTAssertEqual(m.expiryDeadline, 160)
    }
    func testFaultClearsAndStopsStream() throws {
        let d = Driver(), c = Clock(), id = UUID()
        d.initial = update(id, .startup, 1, 0, 0, battery())
        let m = make(d, c)
        defer { m.stop() }
        XCTAssertTrue(m.start())
        let delayed = d.handler
        c.now = 1
        d.emit(update(id, .powerEvent, 1, 0, 1, battery()))
        XCTAssertEqual(m.lifecycle, .failed)
        XCTAssertEqual(m.presentation?.phase, .fault)
        XCTAssertNil(m.presentation?.chargePercent)
        XCTAssertNil(m.expiryDeadline)
        XCTAssertEqual(d.stops, 1)
        delayed?(update(id, .powerEvent, 2, 0, 1, battery()))
        XCTAssertEqual(m.presentation?.phase, .fault)
    }
    func testRestartRejectsPreviousCallbackEvenIfEnvelopeIsValid() throws {
        let d = Driver(), c = Clock(), id = UUID(), next = UUID()
        d.initial = update(id, .startup, 1, 0, 0, battery())
        let m = make(d, c)
        defer { m.stop() }
        XCTAssertTrue(m.start())
        let old = d.handler
        m.stop()
        c.now = 10
        d.initial = update(next, .startup, 1, 0, 10, battery(77))
        XCTAssertTrue(m.start())
        old?(update(next, .powerEvent, 2, 0, 10, battery(99)))
        XCTAssertEqual(m.presentation?.chargePercent, 77)
        XCTAssertEqual(m.lifecycle, .running)
        c.now = 11
        d.emit(update(next, .powerEvent, 2, 0, 11, battery(76)))
        XCTAssertEqual(m.presentation?.chargePercent, 76)
    }
    func testFailedStartAndMockSourceDoNotDisplayValues() throws {
        let d = Driver(), c = Clock()
        d.acceptStart = false
        let m = make(d, c)
        defer { m.stop() }
        XCTAssertFalse(m.start())
        XCTAssertEqual(m.lifecycle, .failed)
        XCTAssertNil(m.presentation)
        d.acceptStart = true
        d.initial = update(UUID(), .startup, 1, 0, 0, battery(source: .mock))
        XCTAssertFalse(m.start())
        XCTAssertEqual(m.presentation?.phase, .fault)
        XCTAssertNil(m.presentation?.chargePercent)
        XCTAssertNil(m.expiryDeadline)
    }
    func testActualMonitorFixtureOwnsOneReadAndCleansUp() throws {
        final class Reader: BatteryReading {
            var reads = 0
            let value: BatterySnapshot
            init(_ value: BatterySnapshot) { self.value = value }
            func snapshot() -> BatterySnapshot { reads += 1; return value }
        }
        let reader = Reader(battery())
        let config = try XCTUnwrap(MonitoringConfiguration())
        let monitor = BatteryMonitor(reader: reader, configuration: config, observeSystem: false)
        let m = BatteryPresentationModel(monitor: monitor, clock: { ProcessInfo.processInfo.systemUptime })
        defer { m.stop() }
        XCTAssertTrue(m.start())
        XCTAssertEqual(reader.reads, 1)
        m.refresh()
        XCTAssertEqual(reader.reads, 1)
        monitor.prepareForSleep()
        XCTAssertNil(m.expiryDeadline)
        XCTAssertEqual(m.presentation?.phase, .sleeping)
        monitor.resumeFromSleep()
        XCTAssertEqual(reader.reads, 2)
        XCTAssertEqual(m.presentation?.phase, .observed)
        m.stop()
        XCTAssertFalse(monitor.isRunning)
        XCTAssertNil(m.expiryDeadline)
    }
}
#endif

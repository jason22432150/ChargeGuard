import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardMonitoring

final class MonitorTests: XCTestCase {
    let snapshot = MockBatteryReader(scenario: .holding).snapshot()

    func testFreshnessBoundaries() {
        var state = MonitorState()
        XCTAssertEqual(state.freshness(at: 0, maxAge: 10), .unavailable)
        state.record(snapshot, at: 5)
        XCTAssertEqual(state.freshness(at: 5, maxAge: 10), .fresh)
        XCTAssertEqual(state.freshness(at: 14.99, maxAge: 10), .fresh)
        XCTAssertEqual(state.freshness(at: 15, maxAge: 10), .stale)
        XCTAssertEqual(state.freshness(at: 4, maxAge: 10), .stale)
        XCTAssertEqual(state.freshness(at: .nan, maxAge: 10), .stale)
        XCTAssertEqual(state.freshness(at: 5, maxAge: 0), .stale)
    }
    func testSleepInvalidatesUntilNewAcquisition() {
        var state = MonitorState()
        state.record(snapshot, at: 10)
        state.sleep()
        state.record(snapshot, at: 11)
        XCTAssertEqual(state.freshness(at: 11, maxAge: 60), .stale)
        state.wake()
        XCTAssertEqual(state.freshness(at: 12, maxAge: 60), .stale)
        state.record(snapshot, at: 12)
        XCTAssertEqual(state.freshness(at: 12, maxAge: 60), .fresh)
        state.reset()
        XCTAssertEqual(state.freshness(at: 12, maxAge: 60), .unavailable)
    }
    func testConfiguration() {
        XCTAssertNil(MonitoringConfiguration(interval: 0))
        XCTAssertNil(MonitoringConfiguration(interval: .infinity))
        XCTAssertNil(MonitoringConfiguration(interval: 301))
        XCTAssertNil(MonitoringConfiguration(debounce: -1))
        XCTAssertNil(MonitoringConfiguration(debounce: 2))
        XCTAssertEqual(MonitoringConfiguration()?.maxAge, 60.25)
    }
    func testLifecycleAndCoalescing() throws {
        XCTAssertTrue(Thread.isMainThread)
        let config = try XCTUnwrap(MonitoringConfiguration(interval: 30, debounce: 0.01))
        let monitor = BatteryMonitor(reader: MockBatteryReader(scenario: .holding),
                                     configuration: config, observeSystem: false)
        defer { monitor.stop() }
        var updates: [MonitorUpdate] = []
        let received = expectation(description: "coalesced power event")
        XCTAssertTrue(monitor.start { update in
            updates.append(update)
            if update.reason == .powerEvent { received.fulfill() }
        })
        XCTAssertFalse(monitor.start { _ in XCTFail("duplicate start") })
        XCTAssertEqual(updates.map(\.reason), [.startup])
        for _ in 0..<20 { monitor.powerChanged() }
        wait(for: [received], timeout: 3)
        XCTAssertEqual(updates.map(\.reason), [.startup, .powerEvent])
        monitor.powerChanged()
        monitor.prepareForSleep()
        XCTAssertEqual(updates.last?.reason, .sleep)
        XCTAssertNil(updates.last?.snapshot)
        XCTAssertEqual(updates.last?.freshness, .stale)
        monitor.powerChanged()
        monitor.resumeFromSleep()
        XCTAssertEqual(updates.last?.reason, .wake)
        XCTAssertEqual(updates.last?.freshness, .fresh)
        monitor.stop()
        monitor.stop()
        XCTAssertEqual(monitor.freshness, .unavailable)
        monitor.powerChanged()
        XCTAssertEqual(updates.map(\.reason), [.startup, .powerEvent, .sleep, .wake])
        XCTAssertTrue(monitor.start { _ in })
    }
}

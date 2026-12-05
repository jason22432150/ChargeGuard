import Foundation
import XCTest
@testable import ChargeGuardCore
#if os(macOS)
import UserNotifications
@testable import ChargeGuardMonitoring
#endif

final class NotificationCoordinatorTests: XCTestCase {
    let enabled = NotificationPreferences(enabled: true)
    // 2025-01-01 23:59:50 UTC, a deterministic midnight fixture.
    let wall = Date(timeIntervalSince1970: 1_735_775_990)
    func make() throws -> NotificationCoordinator {
        try .init(timeZone: TimeZone(secondsFromGMT: 0)!, simulationAllowed: true)
    }
    func evaluate(_ c: NotificationCoordinator, _ events: Set<NotificationEvent>, _ t: Double,
                  preferences: NotificationPreferences? = nil) -> NotificationReport {
        c.evaluate(events, preferences: preferences ?? enabled, now: t, wall: wall.addingTimeInterval(t))
    }
    func testExplicitOptInAndDefaultDisabledPreserveActiveEvents() throws {
        XCTAssertThrowsError(try NotificationCoordinator())
        let c = try make()
        let r = evaluate(c, [.chargingOverheat, .controlReviewRequired], 0, preferences: .init())
        XCTAssertEqual(r.activeEvents, [.controlReviewRequired, .chargingOverheat])
        XCTAssertTrue(r.decisions.allSatisfy { $0.disposition == .disabled })
        XCTAssertFalse(r.executionAuthorized)
        XCTAssertFalse(r.deliveryAuthorized)
        XCTAssertTrue(r.simulated)
        XCTAssertEqual(evaluate(c, [.chargingOverheat], 1).decisions.first?.disposition, .preview)
    }
    func testDuplicateAndExactIntervalBoundary() throws {
        let c = try make()
        XCTAssertEqual(evaluate(c, [.chargingOverheat], 0).decisions.first?.disposition, .preview)
        _ = evaluate(c, [], 1)
        XCTAssertEqual(evaluate(c, [.chargingOverheat], 299.999).decisions.first?.disposition, .duplicate)
        XCTAssertEqual(evaluate(c, [.chargingOverheat], 300).decisions.first?.disposition, .preview)
    }
    func testPriorityCriticalBypassesOnlyGlobalNoncriticalGap() throws {
        let c = try make()
        let first = evaluate(c, [.chargingOverheat, .lowBattery], 0)
        XCTAssertEqual(first.decisions.map(\.disposition), [.preview, .rateLimited])
        let urgent = evaluate(c, [.criticalBattery, .lowBattery, .controlReviewRequired, .helperUnavailable], 1)
        XCTAssertEqual(urgent.activeEvents, [.controlReviewRequired, .criticalBattery, .helperUnavailable])
        XCTAssertEqual(urgent.decisions.map(\.disposition), [.preview, .preview, .rateLimited])
        XCTAssertEqual(evaluate(c, [.criticalBattery], 2).decisions.first?.disposition, .duplicate)
        XCTAssertEqual(evaluate(c, [.helperUnavailable], 30).decisions.first?.disposition, .preview)
    }
    func testThermalMuteUntilNextLocalDayAndSeparateCriticalAlerts() throws {
        let c = try make()
        try c.muteThermalToday(now: 0, wall: wall)
        let muted = evaluate(c, [.chargingOverheat, .dischargingOverheat, .criticalBattery], 1)
        XCTAssertEqual(muted.thermalMuteUntil, wall.addingTimeInterval(10))
        XCTAssertEqual(muted.decisions.map(\.disposition), [.preview, .mutedToday, .mutedToday])
        let next = evaluate(c, [.chargingOverheat], 10)
        XCTAssertNil(next.thermalMuteUntil)
        XCTAssertEqual(next.decisions.first?.disposition, .preview)
    }
    func testDayBoundaryUsesTimeZoneAndCalendarNot24Hours() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let c = try NotificationCoordinator(timeZone: zone, simulationAllowed: true)
        // 2025-03-09 00:00 PST, a 23-hour local day.
        let start = Date(timeIntervalSince1970: 1_741_507_200)
        try c.muteThermalToday(now: 0, wall: start)
        let r = c.evaluate([.overheat], preferences: enabled, now: 0, wall: start)
        XCTAssertEqual(r.thermalMuteUntil, start.addingTimeInterval(23 * 3600))
    }
    func testCategorySwitchesCannotHideCriticalFromActiveEvents() throws {
        let c = try make()
        let r = evaluate(c, [.overheat, .criticalBattery], 0,
                         preferences: .init(enabled: true, thermalReminders: false, batteryReminders: false))
        XCTAssertEqual(r.activeEvents, [.criticalBattery, .overheat])
        XCTAssertEqual(r.decisions.map(\.disposition), [.preview, .categoryDisabled])
    }
    func testInvalidClockStickyAndNeverSchedules() throws {
        for (now, date) in [(0.0, wall), (Double.nan, wall.addingTimeInterval(2)), (2, wall)] {
            let c = try make()
            _ = evaluate(c, [.overheat], 1)
            let r = c.evaluate([.criticalBattery], preferences: enabled, now: now, wall: date)
            XCTAssertTrue(r.clockFault)
            XCTAssertEqual(r.decisions.first?.disposition, .invalidClock)
            XCTAssertEqual(evaluate(c, [.criticalBattery], 100).decisions.first?.disposition, .invalidClock)
            XCTAssertThrowsError(try c.muteThermalToday(now: 100, wall: wall.addingTimeInterval(100)))
        }
    }
    func testPolicySignalsDoNotChangePolicyOrAssertRecovery() throws {
        let settings = PolicySettings(enabled: true, limits: PolicySettings.defaults().limits,
                                      thermal: try .init(enabled: true))
        let snapshot = BatterySnapshot(sampledAt: wall, source: .mock, presence: .present,
            powerSource: .adapter, chargePercent: 10, isCharging: true, adapterConnection: .connected)
        let decision = PolicyEngine.evaluate(.init(settings: settings, freshness: .fresh, snapshot: snapshot,
            thermalSample: .init(celsius: 42, acquiredAt: 0), monotonicNow: 0))
        XCTAssertEqual(NotificationSignals.policy(decision), [.criticalBattery, .chargingOverheat])
        let c = try make()
        try c.muteThermalToday(now: 0, wall: wall)
        _ = evaluate(c, NotificationSignals.policy(decision), 0)
        XCTAssertEqual(decision.intent, .inhibitCharging)
        XCTAssertTrue(decision.thermal.inhibitRequired)
        XCTAssertFalse(decision.executionAuthorized)
        XCTAssertFalse(NotificationSignals.policy(decision).contains(.cooldownVerified))
    }
    #if os(macOS)
    func testAuthorizationMappingWithoutRequestingPermissions() {
        XCTAssertEqual(NotificationAuthorizationReader.map(.notDetermined), .notDetermined)
        XCTAssertEqual(NotificationAuthorizationReader.map(.denied), .denied)
        XCTAssertEqual(NotificationAuthorizationReader.map(.authorized), .authorized)
        XCTAssertEqual(NotificationAuthorizationReader.map(.provisional), .provisional)
    }
    #endif
}

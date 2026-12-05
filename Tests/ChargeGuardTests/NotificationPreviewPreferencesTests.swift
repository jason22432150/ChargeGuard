import Foundation
import XCTest
import ChargeGuardCore

final class NotificationPreviewPreferencesTests: XCTestCase {
    func defaults() throws -> UserDefaults {
        let name = "ChargeGuard.NotificationPreviewTests." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        d.removePersistentDomain(forName: name)
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }
    func enabled() -> NotificationPreviewPreferences {
        var p = NotificationPreviewPreferences()
        p.enabled = true
        return p
    }
    func testDefaultNoWriteAndExplicitOptIn() throws {
        let d = try defaults(), store = NotificationPreviewStore(defaults: d)
        XCTAssertEqual(store.load().state, .defaults)
        XCTAssertNil(d.object(forKey: NotificationPreviewStore.key))
        XCTAssertThrowsError(try NotificationPreviewSession())
        let s = try NotificationPreviewSession(simulationAllowed: true)
        let r = s.evaluate([.criticalBattery], preferences: store.load().preferences)
        XCTAssertEqual(r.decisions.first?.disposition, .disabled)
        XCTAssertFalse(r.deliveryAuthorized)
        XCTAssertFalse(r.executionAuthorized)
    }
    func testRoundTripAndIndependentReset() throws {
        let d = try defaults(), store = NotificationPreviewStore(defaults: d)
        let appearance = AppearancePreferencesStore(defaults: d)
        let policy = PolicyPreviewStore(defaults: d)
        try appearance.save(.init(menuBar: .init(mode: .percentage)))
        var profile = PolicyPreviewPreferences()
        profile.previewEnabled = true
        try policy.save(profile)
        var p = enabled()
        p.thermalReminders = false
        p.batteryReminders = false
        XCTAssertFalse(store.load().preferences.enabled)
        try store.save(p)
        XCTAssertEqual(NotificationPreviewStore(defaults: d).load().preferences, p)
        XCTAssertEqual(store.load().state, .loaded)
        XCTAssertEqual(try store.reset(), .init())
        XCTAssertEqual(appearance.load().preferences.menuBar.mode, .percentage)
        XCTAssertEqual(policy.load().preferences, profile)
    }
    func testCorruptAndFutureRecordsPreserved() throws {
        let d = try defaults(), store = NotificationPreviewStore(defaults: d)
        for raw in [Data("bad".utf8), Data(repeating: 0, count: 4097), Data("{\"schemaVersion\":2}".utf8)] {
            d.set(raw, forKey: NotificationPreviewStore.key)
            XCTAssertEqual(store.load().state, .needsReset)
            XCTAssertFalse(store.load().preferences.enabled)
            XCTAssertThrowsError(try store.save(enabled()))
            XCTAssertEqual(d.data(forKey: NotificationPreviewStore.key), raw)
        }
        _ = try store.reset()
        let raw = try XCTUnwrap(d.data(forKey: NotificationPreviewStore.key))
        let string = try XCTUnwrap(String(data: raw, encoding: .utf8))
        d.set(Data((String(string.dropLast()) + ",\"deliveryAuthorized\":true}").utf8), forKey: NotificationPreviewStore.key)
        XCTAssertEqual(store.load().state, .needsReset)
    }
    func testMuteUntilNextFixtureDayAndCriticalUnaffected() throws {
        let p = enabled(), s = try NotificationPreviewSession(simulationAllowed: true)
        let mute = try s.muteThermalToday(preferences: p)
        XCTAssertEqual(mute.thermalMuteUntil, NotificationPreviewSession.initialWall.addingTimeInterval(10))
        let r = s.evaluate([.criticalBattery, .chargingOverheat], preferences: p)
        XCTAssertEqual(r.decisions.map(\.disposition), [.preview, .mutedToday])
        let next = try s.nextDay(preferences: p)
        XCTAssertEqual(s.elapsed, 10)
        XCTAssertNil(next.thermalMuteUntil)
        XCTAssertEqual(s.evaluate([.chargingOverheat], preferences: p).decisions.first?.disposition, .preview)
    }
    func testRepeatAndGlobalRateLimitOnExplicitTimeline() throws {
        let p = enabled(), s = try NotificationPreviewSession(simulationAllowed: true)
        XCTAssertEqual(s.evaluate([.overheat], preferences: p).decisions.first?.disposition, .preview)
        XCTAssertEqual(s.evaluate([.overheat], preferences: p).decisions.first?.disposition, .duplicate)
        XCTAssertEqual(s.evaluate([.lowBattery], preferences: p).decisions.first?.disposition, .rateLimited)
        _ = try s.advance(seconds: 30, preferences: p)
        XCTAssertEqual(s.evaluate([.lowBattery], preferences: p).decisions.first?.disposition, .preview)
        _ = try s.advance(seconds: 270, preferences: p)
        XCTAssertEqual(s.evaluate([.overheat], preferences: p).decisions.first?.disposition, .preview)
    }
    func testCategorySwitchesAndGlobalSwitch() throws {
        var p = enabled()
        p.thermalReminders = false
        p.batteryReminders = false
        let s = try NotificationPreviewSession(simulationAllowed: true)
        let r = s.evaluate([.criticalBattery, .lowBattery, .overheat], preferences: p)
        XCTAssertEqual(r.activeEvents, [.criticalBattery, .overheat])
        XCTAssertEqual(r.decisions.map(\.disposition), [.preview, .categoryDisabled])
        p.enabled = false
        XCTAssertEqual(s.evaluate([.controlReviewRequired], preferences: p).decisions.first?.disposition, .disabled)
    }
    func testAdvanceBoundedAndFreshSessionDoesNotInheritMute() throws {
        let p = enabled(), s = try NotificationPreviewSession(simulationAllowed: true)
        _ = try s.muteThermalToday(preferences: p)
        for value in [0, -1, Int.max, 86401] {
            XCTAssertThrowsError(try s.advance(seconds: value, preferences: p))
            XCTAssertEqual(s.elapsed, 0)
        }
        for _ in 0..<7 { _ = try s.advance(seconds: 86400, preferences: p) }
        XCTAssertEqual(s.elapsed, NotificationPreviewSession.maximumElapsed)
        XCTAssertThrowsError(try s.advance(seconds: 1, preferences: p))
        let new = try NotificationPreviewSession(simulationAllowed: true)
        XCTAssertNil(new.evaluate([], preferences: p).thermalMuteUntil)
        XCTAssertEqual(new.elapsed, 0)
    }
    func testNotificationMuteDoesNotModifyPolicyPreview() throws {
        var policy = PolicyPreviewPreferences()
        policy.previewEnabled = true
        policy.thermalEnabled = true
        var fixture = PolicyPreviewFixture()
        fixture.temperatureCelsius = 42
        let before = try PolicyPreviewEvaluator.evaluate(policy, fixture: fixture, simulationAllowed: true)
        let s = try NotificationPreviewSession(simulationAllowed: true)
        let p = enabled()
        _ = try s.muteThermalToday(preferences: p)
        let notice = s.evaluate([.chargingOverheat], preferences: p)
        let after = try PolicyPreviewEvaluator.evaluate(policy, fixture: fixture, simulationAllowed: true)
        XCTAssertEqual(notice.decisions.first?.disposition, .mutedToday)
        XCTAssertEqual(before.intent, .inhibitCharging)
        XCTAssertEqual(after.intent, before.intent)
        XCTAssertTrue(after.thermalInhibitRequired)
        XCTAssertFalse(notice.deliveryAuthorized)
        XCTAssertFalse(after.executionAuthorized)
    }
}

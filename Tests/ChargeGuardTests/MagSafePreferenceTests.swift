import Foundation
import XCTest
import ChargeGuardCore

final class MagSafePreferenceTests: XCTestCase {
    func defaults() throws -> UserDefaults {
        let name = "ChargeGuard.MagSafePreferenceTests." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        d.removePersistentDomain(forName: name)
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }
    func enabled() -> MagSafePreviewPreferences {
        var p = MagSafePreviewPreferences()
        p.greenAtOrAboveLimit = true
        return p
    }
    func policy() -> PolicyPreviewPreferences {
        var p = PolicyPreviewPreferences()
        p.previewEnabled = true
        return p
    }
    func fixture(_ soc: Int = 80, cable: MagSafeFixtureCable = .magSafe3) -> MagSafePreferenceFixture {
        var f = MagSafePreferenceFixture()
        f.cable = cable
        f.percent = soc
        return f
    }
    func evaluate(_ f: MagSafePreferenceFixture, policy p: PolicyPreviewPreferences? = nil,
                  preference: MagSafePreviewPreferences? = nil) throws -> MagSafePreviewReport {
        try MagSafePreferenceEvaluator.evaluate(preference ?? enabled(), policy: p ?? policy(),
            fixture: f, simulationAllowed: true)
    }
    func testDefaultsAndExplicitOptIn() throws {
        let d = try defaults(), store = MagSafePreviewStore(defaults: d)
        XCTAssertEqual(store.load().state, .defaults)
        XCTAssertFalse(store.load().preferences.greenAtOrAboveLimit)
        XCTAssertNil(d.object(forKey: MagSafePreviewStore.key))
        XCTAssertThrowsError(try MagSafePreferenceEvaluator.evaluate(enabled(), policy: policy(), fixture: fixture()))
        let r = try evaluate(fixture(), preference: store.load().preferences)
        XCTAssertEqual(r.desiredLED, .systemManaged)
        XCTAssertFalse(r.nativeWritePerformed)
        XCTAssertFalse(r.executionAuthorized)
    }
    func testRoundTripAndResetDoesNotChangeOtherPreferences() throws {
        let d = try defaults(), store = MagSafePreviewStore(defaults: d)
        let policyStore = PolicyPreviewStore(defaults: d)
        let appearance = AppearancePreferencesStore(defaults: d)
        let notification = NotificationPreviewStore(defaults: d)
        var profile = policy()
        profile.upper = 85
        try policyStore.save(profile)
        try appearance.save(.init(menuBar: .init(mode: .percentage)))
        var notice = NotificationPreviewPreferences()
        notice.enabled = true
        try notification.save(notice)
        try store.save(enabled())
        XCTAssertEqual(MagSafePreviewStore(defaults: d).load().preferences, enabled())
        XCTAssertEqual(store.load().state, .loaded)
        XCTAssertEqual(try store.reset(), .init())
        XCTAssertEqual(policyStore.load().preferences, profile)
        XCTAssertEqual(appearance.load().preferences.menuBar.mode, .percentage)
        XCTAssertEqual(notification.load().preferences, notice)
    }
    func testInvalidRecordsPreservedUntilReset() throws {
        let d = try defaults(), store = MagSafePreviewStore(defaults: d)
        for raw in [Data("bad".utf8), Data(repeating: 0, count: 4097), Data("{\"schemaVersion\":2}".utf8)] {
            d.set(raw, forKey: MagSafePreviewStore.key)
            XCTAssertEqual(store.load().state, .needsReset)
            XCTAssertFalse(store.load().preferences.greenAtOrAboveLimit)
            XCTAssertThrowsError(try store.save(enabled()))
            XCTAssertEqual(d.data(forKey: MagSafePreviewStore.key), raw)
        }
        _ = try store.reset()
        let raw = try XCTUnwrap(d.data(forKey: MagSafePreviewStore.key))
        let string = try XCTUnwrap(String(data: raw, encoding: .utf8))
        d.set(Data((String(string.dropLast()) + ",\"nativeWritePerformed\":true}").utf8), forKey: MagSafePreviewStore.key)
        XCTAssertEqual(store.load().state, .needsReset)
    }
    func testSavedPolicyThresholdAndDisabledProfile() throws {
        var p = policy()
        p.upper = 85
        XCTAssertEqual(try evaluate(fixture(84), policy: p).reason, .belowLimit)
        for soc in [85, 90, 100] {
            let r = try evaluate(fixture(soc), policy: p)
            XCTAssertEqual(r.desiredLED, .green)
            XCTAssertNil(r.observedLED)
            XCTAssertFalse(r.nativeWritePerformed)
            XCTAssertFalse(r.executionAuthorized)
        }
        p.previewEnabled = false
        XCTAssertEqual(try evaluate(fixture(95), policy: p).desiredLED, .systemManaged)
    }
    func testCableAndPowerConditions() throws {
        XCTAssertEqual(try evaluate(fixture(cable: .magSafe2)).desiredLED, .green)
        for c in [MagSafeFixtureCable.original, .usbC, .disconnected, .unknown] {
            XCTAssertEqual(try evaluate(fixture(cable: c)).desiredLED, .systemManaged)
        }
        var f = fixture()
        f.power = .charging
        XCTAssertEqual(try evaluate(f).reason, .charging)
        f.power = .disconnected
        XCTAssertEqual(try evaluate(f).desiredLED, .systemManaged)
    }
    func testThermalProtectionIsConservativeAndIndependent() throws {
        var p = policy()
        p.thermalEnabled = true
        XCTAssertEqual(try evaluate(fixture(), policy: p).reason, .protectionActive)
        var f = fixture()
        f.thermalHold = true
        XCTAssertEqual(try evaluate(f).reason, .protectionActive)
        var policyFixture = PolicyPreviewFixture()
        policyFixture.percent = 85
        policyFixture.temperatureCelsius = 42
        let before = try PolicyPreviewEvaluator.evaluate(p, fixture: policyFixture, simulationAllowed: true)
        _ = try evaluate(f, policy: p)
        let after = try PolicyPreviewEvaluator.evaluate(p, fixture: policyFixture, simulationAllowed: true)
        XCTAssertEqual(before.intent, .inhibitCharging)
        XCTAssertEqual(after.intent, before.intent)
        XCTAssertTrue(after.thermalInhibitRequired)
    }
    func testSleepStaleAndReviewRestoreOnlyDesiredPreference() throws {
        var f = fixture()
        f.sleeping = true
        XCTAssertEqual(try evaluate(f).desiredLED, .systemManaged)
        f.sleeping = false
        f.fresh = false
        XCTAssertEqual(try evaluate(f).desiredLED, .systemManaged)
        f.fresh = true
        f.reviewRequired = true
        let r = try evaluate(f)
        XCTAssertEqual(r.desiredLED, .systemManaged)
        XCTAssertFalse(r.nativeWritePerformed)
        XCTAssertNil(r.observedLED)
    }
    func testInvalidFixtureOrPolicyRejected() throws {
        XCTAssertThrowsError(try evaluate(fixture(-1)))
        XCTAssertThrowsError(try evaluate(fixture(101)))
        var p = policy()
        p.lower = 85
        XCTAssertThrowsError(try evaluate(fixture(), policy: p))
    }
}

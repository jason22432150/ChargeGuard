import Foundation
import XCTest
import ChargeGuardCore

final class P06IntegrationTests: XCTestCase {
    func fixture() throws -> UserDefaults {
        let name = "ChargeGuard.P06Integration." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        d.removePersistentDomain(forName: name)
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }
    let keys = [AppearancePreferencesStore.key, PolicyPreviewStore.key,
                NotificationPreviewStore.key, MagSafePreviewStore.key, GeneralPreferencesStore.key]

    func populate(_ d: UserDefaults) throws {
        try AppearancePreferencesStore(defaults: d).save(.init(menuBar: .init(mode: .percentage, colored: true), hideMenuBar: true))
        var policy = PolicyPreviewPreferences()
        policy.previewEnabled = true
        policy.upper = 85
        policy.dischargeAboveLimit = true
        try PolicyPreviewStore(defaults: d).save(policy)
        var notification = NotificationPreviewPreferences()
        notification.enabled = true
        try NotificationPreviewStore(defaults: d).save(notification)
        var led = MagSafePreviewPreferences()
        led.greenAtOrAboveLimit = true
        try MagSafePreviewStore(defaults: d).save(led)
        var general = GeneralPreferences()
        general.language = .english
        general.introductionRead = true
        try GeneralPreferencesStore(defaults: d).save(general)
    }

    func testFiveStoresLoadIndependentlyAcrossInstances() throws {
        let d = try fixture()
        try populate(d)
        let a = AppearancePreferencesStore(defaults: d).load()
        let p = PolicyPreviewStore(defaults: d).load()
        let n = NotificationPreviewStore(defaults: d).load()
        let m = MagSafePreviewStore(defaults: d).load()
        let g = GeneralPreferencesStore(defaults: d).load()
        XCTAssertEqual(Set(keys).count, 5)
        XCTAssertEqual(a.state, .loaded)
        XCTAssertEqual(p.state, .loaded)
        XCTAssertEqual(n.state, .loaded)
        XCTAssertEqual(m.state, .loaded)
        XCTAssertEqual(g.state, .loaded)
        XCTAssertTrue(a.preferences.hideMenuBar)
        XCTAssertEqual(p.preferences.upper, 85)
        XCTAssertTrue(n.preferences.enabled)
        XCTAssertTrue(m.preferences.greenAtOrAboveLimit)
        XCTAssertTrue(g.preferences.introductionRead)
        XCTAssertEqual(g.preferences.language.resolve(preferredLanguages: ["zh-TW"]), .english)
    }

    func testEachMalformedRecordLeavesOtherDomainsByteIdentical() throws {
        let d = try fixture()
        for key in keys {
            try populate(d)
            let original = Dictionary(uniqueKeysWithValues: try keys.map { ($0, try XCTUnwrap(d.data(forKey: $0))) })
            let bad = Data("invalid".utf8)
            d.set(bad, forKey: key)
            switch key {
            case AppearancePreferencesStore.key:
                let s = AppearancePreferencesStore(defaults: d)
                XCTAssertEqual(s.load().state, .needsReset)
                XCTAssertFalse(s.load().preferences.hideMenuBar)
                XCTAssertThrowsError(try s.save(.init()))
            case PolicyPreviewStore.key:
                let s = PolicyPreviewStore(defaults: d)
                XCTAssertEqual(s.load().state, .needsReset)
                XCTAssertFalse(s.load().preferences.previewEnabled)
                XCTAssertThrowsError(try s.save(.init()))
            case NotificationPreviewStore.key:
                let s = NotificationPreviewStore(defaults: d)
                XCTAssertEqual(s.load().state, .needsReset)
                XCTAssertFalse(s.load().preferences.enabled)
                XCTAssertThrowsError(try s.save(.init()))
            case MagSafePreviewStore.key:
                let s = MagSafePreviewStore(defaults: d)
                XCTAssertEqual(s.load().state, .needsReset)
                XCTAssertFalse(s.load().preferences.greenAtOrAboveLimit)
                XCTAssertThrowsError(try s.save(.init()))
            case GeneralPreferencesStore.key:
                let s = GeneralPreferencesStore(defaults: d)
                XCTAssertEqual(s.load().state, .needsReset)
                XCTAssertFalse(s.load().preferences.introductionRead)
                XCTAssertThrowsError(try s.save(.init()))
            default: XCTFail("Unexpected key")
            }
            XCTAssertEqual(d.data(forKey: key), bad)
            for other in keys where other != key { XCTAssertEqual(d.data(forKey: other), original[other]) }
            // Explicitly restore only this isolated fixture before next case.
            d.set(original[key]!, forKey: key)
        }
    }

    func testSavedPolicyAndLEDThresholdAreConsistentAndSimulated() throws {
        let d = try fixture()
        try populate(d)
        let store = PolicyPreviewStore(defaults: d)
        let led = MagSafePreviewStore(defaults: d).load().preferences
        var fixture = MagSafePreferenceFixture()
        fixture.cable = .magSafe3
        fixture.percent = 85
        let saved = store.load().preferences
        var draft = saved
        draft.upper = 90
        XCTAssertEqual(try MagSafePreferenceEvaluator.evaluate(led, policy: store.load().preferences,
            fixture: fixture, simulationAllowed: true).desiredLED, .green)
        try store.save(draft)
        let r = try MagSafePreferenceEvaluator.evaluate(led, policy: store.load().preferences,
            fixture: fixture, simulationAllowed: true)
        XCTAssertEqual(r.desiredLED, .systemManaged)
        XCTAssertEqual(r.reason, .belowLimit)
        XCTAssertNil(r.observedLED)
        XCTAssertFalse(r.nativeWritePerformed)
        XCTAssertFalse(r.executionAuthorized)
    }

    func testAllEnabledPreviewsNeverBecomeObservedBatteryOrAuthority() throws {
        let d = try fixture()
        try populate(d)
        let policy = PolicyPreviewStore(defaults: d).load().preferences
        var example = PolicyPreviewFixture()
        example.percent = 90
        let simulated = try PolicyPreviewEvaluator.evaluate(policy, fixture: example, simulationAllowed: true)
        XCTAssertEqual(simulated.intent, .forceDischarge)
        XCTAssertFalse(simulated.executionAuthorized)
        let n = try NotificationPreviewSession(simulationAllowed: true).evaluate([.criticalBattery],
            preferences: NotificationPreviewStore(defaults: d).load().preferences)
        XCTAssertFalse(n.deliveryAuthorized)
        XCTAssertFalse(n.executionAuthorized)
        var fixture = MagSafePreferenceFixture()
        fixture.cable = .magSafe3
        fixture.percent = 90
        let led = try MagSafePreferenceEvaluator.evaluate(MagSafePreviewStore(defaults: d).load().preferences,
            policy: policy, fixture: fixture, simulationAllowed: true)
        XCTAssertEqual(led.desiredLED, .green)
        XCTAssertFalse(led.nativeWritePerformed)
        let s = try ReadOnlyPresentationSession()
        let id = UUID()
        let actual = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: 0), source: .ioPowerSources,
            presence: .present, powerSource: .battery, chargePercent: 41, isCharging: false, minutesToEmpty: 90)
        let p = s.consume(.init(reason: .startup, freshness: .fresh, snapshot: actual,
            stamp: .init(sessionID: id, generation: 0, sequence: 1, acquiredAt: 0, emittedAt: 0)))
        XCTAssertEqual(p.chargePercent, 41)
        XCTAssertEqual(MenuBarPresentation.describe(p, preferences: AppearancePreferencesStore(defaults: d).load().preferences.menuBar).text, "41%")
        XCTAssertEqual(BatteryPanelEstimate.evaluate(p), .untilEmpty(90))
        XCTAssertFalse(p.physicalControlAvailable)
        XCTAssertFalse(p.notificationDeliveryAvailable)
        XCTAssertFalse(p.nativeLEDControlAvailable)
        XCTAssertFalse(p.executionAuthorized)
        let stale = s.presentation(now: 60)
        XCTAssertEqual(MenuBarPresentation.describe(stale, preferences: .init(mode: .percentage)).text, "—")
        XCTAssertEqual(BatteryPanelEstimate.evaluate(stale), .unavailable)
        XCTAssertNil(stale.chargePercent)
        XCTAssertNil(stale.diagnosticDetails)
    }

    func testLanguageSelectionDoesNotAlterPreviewOrVisibility() throws {
        let d = try fixture()
        try populate(d)
        let g = GeneralPreferencesStore(defaults: d)
        let a = AppearancePreferencesStore(defaults: d)
        let otherKeys = keys.filter { $0 != GeneralPreferencesStore.key }
        let original = Dictionary(uniqueKeysWithValues: try otherKeys.map { ($0, try XCTUnwrap(d.data(forKey: $0))) })
        for choice in InterfaceLanguageChoice.allCases {
            var value = g.load().preferences
            value.language = choice
            try g.save(value)
            XCTAssertTrue(g.load().preferences.introductionRead)
            XCTAssertTrue(a.load().preferences.hideMenuBar)
            XCTAssertFalse(AppearanceVisibility.shouldHide(requested: true, windowReady: false, regularActivation: true, menuReady: true))
            for key in otherKeys { XCTAssertEqual(d.data(forKey: key), original[key]) }
        }
    }
}

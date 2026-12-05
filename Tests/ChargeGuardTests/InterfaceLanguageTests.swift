import Foundation
import XCTest
import ChargeGuardCore

final class InterfaceLanguageTests: XCTestCase {
    func fixture() throws -> UserDefaults {
        let name = "ChargeGuard.GeneralTests." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        d.removePersistentDomain(forName: name)
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }
    func testSystemLanguageResolutionAndFallback() {
        let cases: [([String], InterfaceLanguage)] = [
            (["zh-TW"], .traditional), (["zh-Hant-CN"], .traditional),
            (["zh-HK"], .traditional), (["zh_Hans_TW"], .simplified),
            (["zh-CN"], .simplified), (["zh"], .simplified),
            (["ja-JP", "en-GB"], .english), (["fr-FR", "zh-MO"], .traditional),
            ([], .english), (["ja"], .english)
        ]
        for (list, expected) in cases {
            XCTAssertEqual(InterfaceLanguageChoice.system.resolve(preferredLanguages: list), expected)
        }
    }
    func testExplicitLanguageOverridesSystem() {
        XCTAssertEqual(InterfaceLanguageChoice.traditional.resolve(preferredLanguages: ["en"]), .traditional)
        XCTAssertEqual(InterfaceLanguageChoice.simplified.resolve(preferredLanguages: ["en"]), .simplified)
        XCTAssertEqual(InterfaceLanguageChoice.english.resolve(preferredLanguages: ["zh-TW"]), .english)
    }
    // Script properties can include shared punctuation (e.g. U+00B7).
    // Inspect Unicode ideographs instead of script membership, retaining
    // coverage for supplementary-plane CJK characters.
    private func containsIdeographicText(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.isIdeographic }
    }
    func testEnglishIdeographGuardDistinguishesPunctuation() {
        XCTAssertFalse(containsIdeographicText("Development preview · Read-only"))
        XCTAssertFalse(containsIdeographicText("Alerts: on; sounds: off — 80%"))
        XCTAssertTrue(containsIdeographicText("Battery 電池"))
        XCTAssertTrue(containsIdeographicText("Battery 电池"))
        XCTAssertTrue(containsIdeographicText("Battery 𠀀"))
    }
    func testAllCatalogEntriesAndPlaceholders() {
        XCTAssertGreaterThan(InterfaceStrings.keys.count, 150)
        for key in InterfaceStrings.keys {
            for language in InterfaceLanguage.allCases {
                let value = InterfaceStrings.text(key, language: language, arguments: ["ONE", "TWO"])
                XCTAssertFalse(value.isEmpty, key)
                XCTAssertFalse(value.contains("{0}"), key)
                XCTAssertFalse(value.contains("{1}"), key)
                XCTAssertEqual(value.contains("ONE"), key.contains("{0}"), key)
                XCTAssertEqual(value.contains("TWO"), key.contains("{1}"), key)
                if language == .english {
                    XCTAssertFalse(containsIdeographicText(value), key)
                }
            }
        }
        XCTAssertEqual(InterfaceStrings.text("充電下限：{0}%", language: .english, arguments: ["25"]), "Lower limit: 25%")
        XCTAssertEqual(InterfaceStrings.text("充電下限：{0}%", language: .simplified, arguments: ["25"]), "充电下限：25%")
    }
    func testArgumentsNotRecursivelyExpanded() {
        XCTAssertEqual(InterfaceStrings.text("版本：{0}（{1}）", language: .english,
            arguments: ["{1}", "1"]), "Version: {1} (1)")
    }
    func testDefaultNoWriteAndAcknowledgementRoundTrip() throws {
        let d = try fixture(), store = GeneralPreferencesStore(defaults: d)
        XCTAssertEqual(store.load().state, .defaults)
        XCTAssertFalse(store.load().preferences.introductionRead)
        XCTAssertNil(d.object(forKey: GeneralPreferencesStore.key))
        var p = store.load().preferences
        p.language = .traditional
        p.introductionRead = true
        try store.save(p)
        XCTAssertEqual(GeneralPreferencesStore(defaults: d).load().preferences, p)
    }
    func testCorruptRecordsPreservedAndResetExplicit() throws {
        let d = try fixture(), store = GeneralPreferencesStore(defaults: d)
        for raw in [Data("bad".utf8), Data(repeating: 0, count: 4097), Data("{\"schemaVersion\":2}".utf8)] {
            d.set(raw, forKey: GeneralPreferencesStore.key)
            XCTAssertEqual(store.load().state, .needsReset)
            XCTAssertEqual(store.load().preferences, .init())
            XCTAssertThrowsError(try store.save(.init()))
            XCTAssertEqual(d.data(forKey: GeneralPreferencesStore.key), raw)
        }
        XCTAssertEqual(try store.reset(), .init())
        XCTAssertEqual(store.load().state, .loaded)
    }
    func testResetDoesNotModifyOtherPreferences() throws {
        let d = try fixture(), store = GeneralPreferencesStore(defaults: d)
        let a = AppearancePreferencesStore(defaults: d)
        let p = PolicyPreviewStore(defaults: d)
        let n = NotificationPreviewStore(defaults: d)
        let m = MagSafePreviewStore(defaults: d)
        try a.save(.init(menuBar: .init(mode: .percentage)))
        var policy = PolicyPreviewPreferences()
        policy.previewEnabled = true
        try p.save(policy)
        var notification = NotificationPreviewPreferences()
        notification.enabled = true
        try n.save(notification)
        var led = MagSafePreviewPreferences()
        led.greenAtOrAboveLimit = true
        try m.save(led)
        _ = try store.reset()
        XCTAssertEqual(a.load().preferences.menuBar.mode, .percentage)
        XCTAssertEqual(p.load().preferences, policy)
        XCTAssertEqual(n.load().preferences, notification)
        XCTAssertEqual(m.load().preferences, led)
    }
}

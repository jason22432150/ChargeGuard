import Foundation
import XCTest
import ChargeGuardCore

final class AppearancePreferencesTests: XCTestCase {
    func fixture() throws -> UserDefaults {
        let name = "ChargeGuard.AppearanceTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }
    func testDefaultsAreVisibleAndDoNotWrite() throws {
        let defaults = try fixture(), store = AppearancePreferencesStore(defaults: defaults)
        let r = store.load()
        XCTAssertEqual(r.state, .defaults)
        XCTAssertEqual(r.preferences, .init())
        XCTAssertFalse(r.preferences.hideMenuBar)
        XCTAssertNil(defaults.object(forKey: AppearancePreferencesStore.key))
    }
    func testAllModesRoundTripAcrossStoreInstances() throws {
        let defaults = try fixture(), store = AppearancePreferencesStore(defaults: defaults)
        for mode in MenuBarMode.allCases {
            let p = AppearancePreferences(menuBar: .init(mode: mode, colored: true, powerIndicator: false),
                                          hideMenuBar: true)
            try store.save(p)
            let loaded = AppearancePreferencesStore(defaults: defaults).load()
            XCTAssertEqual(loaded.state, .loaded)
            XCTAssertEqual(loaded.preferences, p)
            XCTAssertLessThanOrEqual(try XCTUnwrap(defaults.data(forKey: AppearancePreferencesStore.key)).count,
                                     AppearancePreferencesStore.maximumBytes)
        }
    }
    func testDraftMutationDoesNotPersistUntilSave() throws {
        let defaults = try fixture(), store = AppearancePreferencesStore(defaults: defaults)
        var draft = store.load().preferences
        draft.menuBar.mode = .percentage
        draft.hideMenuBar = true
        XCTAssertEqual(store.load().preferences, .init())
        try store.save(draft)
        XCTAssertEqual(store.load().preferences, draft)
    }
    func testInvalidAndFutureRecordsStayUntouchedUntilReset() throws {
        let defaults = try fixture(), store = AppearancePreferencesStore(defaults: defaults)
        let records: [Data] = [
            Data("not JSON".utf8),
            Data("{\"preferences\":{\"hideMenuBar\":true,\"menuBar\":{\"colored\":true,\"mode\":\"fixed\",\"powerIndicator\":true}},\"schemaVersion\":2}".utf8),
            Data(repeating: 0, count: AppearancePreferencesStore.maximumBytes + 1),
            Data("{\"preferences\":{\"hideMenuBar\":true,\"menuBar\":{\"colored\":true,\"mode\":\"future\",\"powerIndicator\":true}},\"schemaVersion\":1}".utf8)
        ]
        for raw in records {
            defaults.set(raw, forKey: AppearancePreferencesStore.key)
            let loaded = store.load()
            XCTAssertEqual(loaded.state, .needsReset)
            XCTAssertFalse(loaded.preferences.hideMenuBar)
            XCTAssertThrowsError(try store.save(.init()))
            XCTAssertEqual(defaults.data(forKey: AppearancePreferencesStore.key), raw)
            XCTAssertEqual(try store.reset(), .init())
            XCTAssertEqual(store.load().state, .loaded)
        }
    }
    func testUnexpectedFieldsAndDuplicateKeysFailCanonicalCheck() throws {
        let defaults = try fixture(), store = AppearancePreferencesStore(defaults: defaults)
        try store.save(.init())
        let raw = try XCTUnwrap(defaults.data(forKey: AppearancePreferencesStore.key))
        let string = try XCTUnwrap(String(data: raw, encoding: .utf8))
        for suffix in [",\"executionAuthorized\":true}", ",\"schemaVersion\":1}"] {
            defaults.set(Data((String(string.dropLast()) + suffix).utf8), forKey: AppearancePreferencesStore.key)
            XCTAssertEqual(store.load().state, .needsReset)
        }
    }
    func testResetOnlyAffectsAppearanceKey() throws {
        let defaults = try fixture(), store = AppearancePreferencesStore(defaults: defaults)
        defaults.set("unchanged", forKey: "unrelated")
        defaults.set("bad type", forKey: AppearancePreferencesStore.key)
        XCTAssertEqual(store.load().state, .needsReset)
        XCTAssertThrowsError(try store.save(.init()))
        _ = try store.reset()
        XCTAssertEqual(defaults.string(forKey: "unrelated"), "unchanged")
        XCTAssertEqual(store.load().preferences, .init())
    }
    func testHidingRequiresAllAlternativeEntryConditions() {
        for requested in [false, true] {
            for window in [false, true] {
                for regular in [false, true] {
                    for menu in [false, true] {
                        XCTAssertEqual(AppearanceVisibility.shouldHide(requested: requested, windowReady: window,
                            regularActivation: regular, menuReady: menu), requested && window && regular && menu)
                    }
                }
            }
        }
    }
}

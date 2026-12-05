import Foundation
import XCTest
import ChargeGuardCore

final class PolicyPreviewPreferencesTests: XCTestCase {
    func defaults() throws -> UserDefaults {
        let name = "ChargeGuard.PolicyPreviewTests." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        d.removePersistentDomain(forName: name)
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }
    func enabled() -> PolicyPreviewPreferences {
        var p = PolicyPreviewPreferences()
        p.previewEnabled = true
        return p
    }
    func fixture(_ soc: Int, power: PolicyPreviewPower = .charging,
                 temperature: Int? = 35, moment: PolicyPreviewMoment = .awake) -> PolicyPreviewFixture {
        var f = PolicyPreviewFixture()
        f.percent = soc
        f.power = power
        f.temperatureCelsius = temperature
        f.moment = moment
        return f
    }
    func testDefaultDisabledAndExplicitOptIn() throws {
        let p = PolicyPreviewPreferences()
        XCTAssertThrowsError(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(95)))
        let r = try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(95), simulationAllowed: true)
        XCTAssertEqual(r.intent, .none)
        XCTAssertFalse(r.executionAuthorized)
        XCTAssertFalse(r.physicalControlAvailable)
        XCTAssertTrue(r.simulated)
    }
    func testValidationDoesNotSaveInvalidDraft() throws {
        let d = try defaults(), store = PolicyPreviewStore(defaults: d)
        var p = enabled()
        p.lower = 80
        p.upper = 80
        XCTAssertThrowsError(try store.save(p))
        XCTAssertNil(d.object(forKey: PolicyPreviewStore.key))
        p.lower = 25
        p.maximumCelsius = 51
        XCTAssertThrowsError(try p.validatedSettings())
        p.maximumCelsius = 40
        p.cooldownSeconds = 29
        XCTAssertThrowsError(try p.validatedSettings())
        XCTAssertEqual(store.load().state, .defaults)
    }
    func testRoundTripAndResetSeparateFromAppearance() throws {
        let d = try defaults(), store = PolicyPreviewStore(defaults: d)
        let appearance = AppearancePreferencesStore(defaults: d)
        try appearance.save(.init(menuBar: .init(mode: .percentage)))
        var p = enabled()
        p.dischargeAboveLimit = true
        p.thermalEnabled = true
        p.inhibitBeforeSleep = true
        try store.save(p)
        XCTAssertEqual(PolicyPreviewStore(defaults: d).load().preferences, p)
        XCTAssertEqual(store.load().state, .loaded)
        XCTAssertEqual(try store.reset(), .init())
        XCTAssertEqual(appearance.load().preferences.menuBar.mode, .percentage)
    }
    func testCorruptAndUnknownRecordPreserved() throws {
        let d = try defaults(), store = PolicyPreviewStore(defaults: d)
        for data in [Data("bad".utf8), Data(repeating: 0, count: 4097),
                     Data("{\"schemaVersion\":2}".utf8)] {
            d.set(data, forKey: PolicyPreviewStore.key)
            XCTAssertEqual(store.load().state, .needsReset)
            XCTAssertFalse(store.load().preferences.previewEnabled)
            XCTAssertThrowsError(try store.save(enabled()))
            XCTAssertEqual(d.data(forKey: PolicyPreviewStore.key), data)
        }
        _ = try store.reset()
        XCTAssertEqual(store.load().state, .loaded)
    }
    func testThresholdAndDischargePreview() throws {
        var p = enabled()
        XCTAssertEqual(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(25), simulationAllowed: true).intent, .allowCharging)
        XCTAssertEqual(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(80), simulationAllowed: true).intent, .inhibitCharging)
        p.dischargeAboveLimit = true
        XCTAssertEqual(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(85), simulationAllowed: true).intent, .forceDischarge)
        XCTAssertEqual(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(85, power: .disconnected), simulationAllowed: true).intent, .none)
        XCTAssertEqual(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(60, power: .adapterHolding), simulationAllowed: true).intent, .inhibitCharging)
    }
    func testThermalPriorityAndMissingTemperature() throws {
        var p = enabled()
        p.thermalEnabled = true
        p.dischargeAboveLimit = true
        for t in [40, nil] as [Int?] {
            let r = try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(85, temperature: t), simulationAllowed: true)
            XCTAssertEqual(r.intent, .inhibitCharging)
            XCTAssertTrue(r.thermalInhibitRequired)
            XCTAssertFalse(r.executionAuthorized)
        }
        XCTAssertEqual(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(85), simulationAllowed: true).intent, .forceDischarge)
    }
    func testSleepPrioritiesAndNoNewForcedDischarge() throws {
        var p = enabled()
        p.dischargeAboveLimit = true
        p.inhibitBeforeSleep = true
        XCTAssertEqual(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(60, moment: .preparingSleep), simulationAllowed: true).intent, .inhibitCharging)
        XCTAssertEqual(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(95, moment: .preparingSleep), simulationAllowed: true).intent, .inhibitCharging)
        XCTAssertEqual(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(10, moment: .preparingSleep), simulationAllowed: true).intent, .allowCharging)
        p.thermalEnabled = true
        XCTAssertEqual(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(10, temperature: 42, moment: .preparingSleep), simulationAllowed: true).intent, .inhibitCharging)
    }
    func testInvalidFixturesAndIndependentEvaluations() throws {
        var p = enabled()
        p.thermalEnabled = true
        XCTAssertThrowsError(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(101), simulationAllowed: true))
        XCTAssertThrowsError(try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(60, temperature: -1), simulationAllowed: true))
        let first = try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(60, temperature: 42), simulationAllowed: true)
        XCTAssertTrue(first.thermalInhibitRequired)
        let next = try PolicyPreviewEvaluator.evaluate(p, fixture: fixture(60), simulationAllowed: true)
        XCTAssertFalse(next.thermalInhibitRequired)
        XCTAssertEqual(next.intent, .allowCharging)
        XCTAssertFalse(next.executionAuthorized)
    }
}

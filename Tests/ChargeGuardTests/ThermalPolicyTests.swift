import Foundation
import XCTest
import ChargeGuardCore

final class ThermalPolicyTests: XCTestCase {
    func settings(discharge: Bool = false, enabled: Bool = true,
                  thermal: ThermalSettings? = nil) throws -> PolicySettings {
        let value = try thermal ?? ThermalSettings(enabled: true)
        return PolicySettings(enabled: enabled, limits: PolicySettings.defaults().limits,
                              aboveLimitMode: discharge ? .discharge : .maintain, thermal: value)
    }
    func input(_ settings: PolicySettings, temp: Double? = 36, at: Double = 0,
               now: Double? = nil, soc: Double = 60, charging: Bool = true,
               power: PowerSource = .adapter, connection: AdapterConnection = .connected,
               source: ReadingSource = .mock, freshness: Freshness = .fresh, sleeping: Bool = false) -> PolicyInput {
        let snapshot = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: 0), source: source,
            presence: .present, powerSource: power, chargePercent: soc, isCharging: charging,
            details: BatteryDetails(sampledAt: Date(), temperature: BatteryMetric(value: 99, unit: "C", source: "unverified")),
            adapterConnection: connection)
        return .init(settings: settings, freshness: freshness, snapshot: snapshot, sleeping: sleeping,
                     thermalSample: temp.map { ThermalSample(celsius: $0, acquiredAt: at) },
                     monotonicNow: now ?? at)
    }
    func testDefaultsAndValidation() throws {
        XCTAssertFalse(PolicySettings.defaults().thermal.enabled)
        XCTAssertEqual(ThermalSettings.defaults().recoveryCelsius, 37)
        XCTAssertThrowsError(try ThermalSettings(maximumCelsius: 29))
        XCTAssertThrowsError(try ThermalSettings(maximumCelsius: 51))
        XCTAssertThrowsError(try ThermalSettings(hysteresisCelsius: 1))
        XCTAssertThrowsError(try ThermalSettings(cooldownSeconds: 0))
        let value = try settings()
        XCTAssertEqual(try JSONDecoder().decode(PolicySettings.self, from: JSONEncoder().encode(value)), value)
        let legacy = #"{"enabled":true,"limits":{"lower":25,"upper":80},"aboveLimitMode":"maintain","sleepChargingMode":"maintain"}"#
        XCTAssertFalse(try JSONDecoder().decode(PolicySettings.self, from: Data(legacy.utf8)).thermal.enabled)
        XCTAssertThrowsError(try JSONDecoder().decode(ThermalSettings.self, from: Data(
            #"{"enabled":true,"maximumCelsius":55,"hysteresisCelsius":3,"cooldownSeconds":120}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(PolicySettings.self, from: Data(
            #"{"enabled":true,"limits":{"lower":25,"upper":80},"aboveLimitMode":"maintain","sleepChargingMode":"maintain","thermal":null}"#.utf8)))
    }
    func testThresholdAndLowChargePriority() throws {
        let s = try settings()
        XCTAssertEqual(PolicyEngine.evaluate(input(s, temp: 39.999, soc: 10)).intent, .allowCharging)
        let hot = PolicyEngine.evaluate(input(s, temp: 40, soc: 10))
        XCTAssertEqual(hot.intent, .inhibitCharging)
        XCTAssertEqual(hot.state, .thermalHold)
        XCTAssertEqual(hot.thermal.warning, .chargingOverheat)
        XCTAssertTrue(hot.thermal.inhibitRequired)
        XCTAssertFalse(hot.executionAuthorized)
    }
    func testCooldownAndSavedLatch() throws {
        let s = try settings()
        var d = PolicyEngine.evaluate(input(s, temp: 36))
        XCTAssertEqual(d.nextMemory.latch, .charging)
        d = PolicyEngine.evaluate(input(s, temp: 40, at: 1), memory: d.nextMemory)
        for t in [2.0, 62, 121] {
            d = PolicyEngine.evaluate(input(s, temp: 37, at: t, charging: false), memory: d.nextMemory)
            XCTAssertEqual(d.state, .thermalHold)
        }
        d = PolicyEngine.evaluate(input(s, temp: 37, at: 122, charging: false), memory: d.nextMemory)
        XCTAssertEqual(d.thermal.status, .normal)
        XCTAssertEqual(d.intent, .allowCharging)
        XCTAssertFalse(d.executionAuthorized)
    }
    func testHysteresisAndHotReset() throws {
        let s = try settings()
        var d = PolicyEngine.evaluate(input(s, temp: 41))
        d = PolicyEngine.evaluate(input(s, temp: 37, at: 1), memory: d.nextMemory)
        XCTAssertEqual(d.nextMemory.thermal.coolingSince, 1)
        d = PolicyEngine.evaluate(input(s, temp: 37.01, at: 30), memory: d.nextMemory)
        XCTAssertNil(d.nextMemory.thermal.coolingSince)
        d = PolicyEngine.evaluate(input(s, temp: 37, at: 31), memory: d.nextMemory)
        d = PolicyEngine.evaluate(input(s, temp: 40, at: 60), memory: d.nextMemory)
        XCTAssertEqual(d.thermal.status, .overheated)
        XCTAssertNil(d.nextMemory.thermal.coolingSince)
    }
    func testInvalidTemperatureFailsClosed() throws {
        let s = try settings()
        let values: [Double?] = [nil, .nan, .infinity, -1, 91]
        for value in values {
            let d = PolicyEngine.evaluate(input(s, temp: value))
            XCTAssertEqual(d.thermal.status, .unavailable)
            XCTAssertEqual(d.intent, .inhibitCharging)
            XCTAssertEqual(d.thermal.warning, .temperatureUnavailable)
        }
        XCTAssertEqual(PolicyEngine.evaluate(input(s, at: 10, now: 9)).thermal.status, .unavailable)
        XCTAssertEqual(PolicyEngine.evaluate(input(s, at: 0, now: 61)).thermal.status, .unavailable)
    }
    func testDuplicateGapAndOutOfOrder() throws {
        let s = try settings()
        let hot = PolicyEngine.evaluate(input(s, temp: 41))
        let cool = PolicyEngine.evaluate(input(s, temp: 37, at: 1), memory: hot.nextMemory)
        let repeatSample = PolicyEngine.evaluate(input(s, temp: 37, at: 1, now: 60), memory: cool.nextMemory)
        XCTAssertEqual(repeatSample.nextMemory.thermal.coolingSince, 1)
        XCTAssertEqual(repeatSample.thermal.status, .cooling)
        let gap = PolicyEngine.evaluate(input(s, temp: 37, at: 62), memory: repeatSample.nextMemory)
        XCTAssertEqual(gap.nextMemory.thermal.coolingSince, 62)
        XCTAssertEqual(PolicyEngine.evaluate(input(s, temp: 37, at: 61), memory: gap.nextMemory).thermal.status, .unavailable)
        XCTAssertEqual(PolicyEngine.evaluate(input(s, temp: 36, at: 62), memory: gap.nextMemory).thermal.status, .unavailable)
    }
    func testOverheatInterruptsDischargeAndRestorationInhibitsCharging() throws {
        let s = try settings(discharge: true)
        let start = PolicyEngine.evaluate(input(s, soc: 95))
        XCTAssertEqual(start.intent, .forceDischarge)
        let hot = PolicyEngine.evaluate(input(s, temp: 41, at: 1, soc: 94,
            charging: false, power: .battery), memory: start.nextMemory)
        XCTAssertEqual(hot.intent, .restoreAdapter)
        XCTAssertTrue(hot.thermal.inhibitRequired)
        XCTAssertEqual(hot.thermal.warning, .dischargingOverheat)
        XCTAssertEqual(hot.nextMemory.latch, .restoringAdapter)
        let restored = PolicyEngine.evaluate(input(s, temp: 41, at: 2, soc: 94, charging: false), memory: hot.nextMemory)
        XCTAssertEqual(restored.intent, .inhibitCharging)
        XCTAssertEqual(restored.state, .thermalHold)
        XCTAssertFalse(restored.executionAuthorized)
    }
    func testUnpluggedOverheatWarnsWithoutControl() throws {
        let s = try settings()
        let d = PolicyEngine.evaluate(input(s, temp: 42, charging: false, power: .battery, connection: .disconnected))
        XCTAssertEqual(d.state, .monitorOnly)
        XCTAssertEqual(d.intent, .none)
        XCTAssertEqual(d.thermal.warning, .dischargingOverheat)
    }
    func testSleepAndSettingChangeResetCooling() throws {
        let s = try settings()
        let hot = PolicyEngine.evaluate(input(s, temp: 41))
        let cool = PolicyEngine.evaluate(input(s, temp: 37, at: 1), memory: hot.nextMemory)
        let sleeping = PolicyEngine.evaluate(input(s, temp: 37, at: 20, sleeping: true), memory: cool.nextMemory)
        XCTAssertEqual(sleeping.intent, .none)
        XCTAssertNil(sleeping.nextMemory.thermal.coolingSince)
        let wake = PolicyEngine.evaluate(input(s, temp: 37, at: 21), memory: sleeping.nextMemory)
        XCTAssertEqual(wake.nextMemory.thermal.coolingSince, 21)
        let changed = try settings(thermal: ThermalSettings(enabled: true, maximumCelsius: 42))
        let next = PolicyEngine.evaluate(input(changed, temp: 37, at: 30), memory: wake.nextMemory)
        XCTAssertEqual(next.nextMemory.thermal.coolingSince, 30)
        XCTAssertTrue(next.thermal.inhibitRequired)
    }
    func testDisabledAndRealNeverApplyThermalIntent() throws {
        let s = try settings()
        let hot = PolicyEngine.evaluate(input(s, temp: 41))
        let real = PolicyEngine.evaluate(input(s, temp: 41, source: .ioPowerSources), memory: hot.nextMemory)
        XCTAssertEqual(real.intent, .none)
        XCTAssertEqual(real.nextMemory, PolicyMemory())
        let disabled = try settings(enabled: false)
        let d = PolicyEngine.evaluate(input(disabled, temp: 41), memory: hot.nextMemory)
        XCTAssertEqual(d.state, .systemManaged)
        XCTAssertEqual(d.thermal.status, .disabled)
        XCTAssertEqual(d.nextMemory, PolicyMemory())
    }
    func testJSONSeparatesWarningFromConstraint() throws {
        let d = PolicyEngine.evaluate(input(try settings(), temp: 41))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as? [String: Any])
        let thermal = try XCTUnwrap(value["thermal"] as? [String: Any])
        XCTAssertEqual(thermal["inhibitRequired"] as? Bool, true)
        XCTAssertEqual(thermal["warning"] as? String, "chargingOverheat")
        XCTAssertEqual(value["executionAuthorized"] as? Bool, false)
    }
}

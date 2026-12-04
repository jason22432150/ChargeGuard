import Foundation
import XCTest
import ChargeGuardCore

final class ChargeHysteresisTests: XCTestCase {
    let date = Date(timeIntervalSince1970: 0)
    let active = PolicySettings(enabled: true, limits: PolicySettings.defaults().limits)

    func input(_ soc: Double, charging: Bool = false, settings: PolicySettings? = nil,
               source: ReadingSource = .mock, power: PowerSource = .adapter,
               freshness: Freshness = .fresh, sleeping: Bool = false) -> PolicyInput {
        .init(settings: settings ?? active, freshness: freshness,
              snapshot: BatterySnapshot(sampledAt: date, source: source, presence: .present,
                  powerSource: power, chargePercent: soc, isCharging: charging,
                  adapterConnection: power == .adapter ? .connected : power == .battery ? .disconnected : .unknown), sleeping: sleeping)
    }

    func testInclusiveBoundariesAndFractions() {
        for soc in [0.0, 24.999, 25] {
            let d = PolicyEngine.evaluate(input(soc))
            XCTAssertEqual(d.state, .chargingAllowed)
            XCTAssertEqual(d.intent, .allowCharging)
            XCTAssertEqual(d.reason, .atOrBelowLowerLimit)
            XCTAssertEqual(d.nextMemory.latch, .charging)
            XCTAssertFalse(d.executionAuthorized)
        }
        for soc in [80.0, 80.001, 100] {
            let d = PolicyEngine.evaluate(input(soc, charging: true))
            XCTAssertEqual(d.state, .holding)
            XCTAssertEqual(d.intent, .inhibitCharging)
            XCTAssertEqual(d.reason, .atOrAboveUpperLimit)
            XCTAssertEqual(d.nextMemory.latch, .holding)
            XCTAssertFalse(d.executionAuthorized)
        }
    }
    func testCompleteHysteresisCycle() {
        var memory = PolicyMemory()
        let steps: [(Double, PolicyState)] = [
            (25, .chargingAllowed), (26, .chargingAllowed), (79.999, .chargingAllowed),
            (80, .holding), (79.999, .holding), (80, .holding), (79, .holding),
            (25.001, .holding), (25, .chargingAllowed), (25.001, .chargingAllowed)
        ]
        for (soc, expected) in steps {
            let d = PolicyEngine.evaluate(input(soc), memory: memory)
            XCTAssertEqual(d.state, expected)
            XCTAssertFalse(d.executionAuthorized)
            memory = d.nextMemory
        }
    }
    func testInitialInBandUsesObservation() {
        let a = PolicyEngine.evaluate(input(60, charging: true))
        let b = PolicyEngine.evaluate(input(60, charging: false))
        XCTAssertEqual(a.reason, .initialObservedCharging)
        XCTAssertEqual(a.state, .chargingAllowed)
        XCTAssertEqual(b.reason, .initialObservedHolding)
        XCTAssertEqual(b.state, .holding)
        XCTAssertEqual(PolicyEngine.evaluate(input(60, charging: false), memory: a.nextMemory).reason, .latchedCharging)
        XCTAssertEqual(PolicyEngine.evaluate(input(60, charging: true), memory: b.nextMemory).reason, .latchedHolding)
    }
    func testSettingsChangeInvalidatesLatch() throws {
        let prior = PolicyEngine.evaluate(input(80)).nextMemory
        let changed = PolicySettings(enabled: true, limits: try ChargeLimits(lower: 30, upper: 90))
        let d = PolicyEngine.evaluate(input(60, charging: true, settings: changed), memory: prior)
        XCTAssertEqual(d.reason, .initialObservedCharging)
        XCTAssertEqual(d.nextMemory.settings, changed)
        let tightened = PolicySettings(enabled: true, limits: try ChargeLimits(lower: 30, upper: 50))
        XCTAssertEqual(PolicyEngine.evaluate(input(60, charging: true, settings: tightened),
                                             memory: prior).reason, .atOrAboveUpperLimit)
    }
    func testEveryBlockedGateClearsMemory() {
        let prior = PolicyEngine.evaluate(input(80)).nextMemory
        let invalid: [PolicyInput] = [
            input(60, settings: .defaults()), input(60, sleeping: true),
            input(60, freshness: .stale), input(60, freshness: .unavailable),
            input(60, source: .ioPowerSources), input(60, source: .unsupported),
            input(60, power: .battery), input(60, charging: true, power: .battery),
            input(60, power: .unknown), input(.nan),
            .init(settings: active, freshness: .fresh, snapshot: nil)
        ]
        for value in invalid {
            let d = PolicyEngine.evaluate(value, memory: prior)
            XCTAssertEqual(d.intent, .none)
            XCTAssertEqual(d.nextMemory, PolicyMemory())
            XCTAssertFalse(d.executionAuthorized)
            XCTAssertEqual(PolicyEngine.evaluate(input(60, charging: true),
                                                 memory: d.nextMemory).reason, .initialObservedCharging)
        }
    }
    func testDischargeSettingStartsOnlyAboveTarget() {
        let settings = PolicySettings(enabled: true, limits: active.limits, aboveLimitMode: .discharge)
        let d = PolicyEngine.evaluate(input(95, charging: true, settings: settings))
        XCTAssertEqual(d.intent, .forceDischarge)
        XCTAssertEqual(d.state, .discharging)
        XCTAssertFalse(d.executionAuthorized)
        XCTAssertEqual(PolicyEngine.evaluate(input(80, settings: settings)).intent, .inhibitCharging)
    }
    func testAllSOCValuesRealSourceNeverProducesIntent() {
        for soc in 0...100 {
            for charging in [true, false] {
                let d = PolicyEngine.evaluate(input(Double(soc), charging: charging, source: .ioPowerSources))
                XCTAssertEqual(d.intent, .none)
                XCTAssertEqual(d.state, .monitorOnly)
                XCTAssertEqual(d.nextMemory, PolicyMemory())
                XCTAssertFalse(d.executionAuthorized)
            }
        }
    }
    func testAllValidLimitPairsAtEdges() throws {
        for lower in 10...90 {
            for upper in max(15, lower + 1)...100 {
                let settings = PolicySettings(enabled: true, limits: try ChargeLimits(lower: lower, upper: upper))
                let low = PolicyEngine.evaluate(input(Double(lower), settings: settings))
                let high = PolicyEngine.evaluate(input(Double(upper), settings: settings), memory: low.nextMemory)
                let middle = (Double(lower) + Double(upper)) / 2
                XCTAssertEqual(low.intent, .allowCharging)
                XCTAssertEqual(high.intent, .inhibitCharging)
                XCTAssertEqual(PolicyEngine.evaluate(input(middle, settings: settings), memory: low.nextMemory).intent, .allowCharging)
                XCTAssertEqual(PolicyEngine.evaluate(input(middle, charging: true, settings: settings), memory: high.nextMemory).intent, .inhibitCharging)
                XCTAssertFalse(high.executionAuthorized)
            }
        }
    }
    func testDeterministicAndIdempotentDesiredIntent() {
        let value = input(80, charging: true)
        let first = PolicyEngine.evaluate(value)
        XCTAssertEqual(first, PolicyEngine.evaluate(value, memory: first.nextMemory))
        XCTAssertEqual(first, PolicyEngine.evaluate(value))
    }
    func testDecisionJSONContainsNoAuthorization() throws {
        let d = PolicyEngine.evaluate(input(80))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as? [String: Any])
        XCTAssertEqual(json["intent"] as? String, "inhibitCharging")
        XCTAssertEqual(json["executionAuthorized"] as? Bool, false)
        let memory = try XCTUnwrap(json["nextMemory"] as? [String: Any])
        XCTAssertEqual(memory["latch"] as? String, "holding")
    }
}

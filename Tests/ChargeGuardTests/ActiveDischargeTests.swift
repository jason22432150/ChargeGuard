import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardMonitoring

final class ActiveDischargeTests: XCTestCase {
    let active = PolicySettings(enabled: true, limits: PolicySettings.defaults().limits, aboveLimitMode: .discharge)
    func input(_ soc: Double = 90, source: ReadingSource = .mock,
               power: PowerSource = .adapter, connection: AdapterConnection = .connected,
               charging: Bool = false, settings: PolicySettings? = nil,
               freshness: Freshness = .fresh, sleeping: Bool = false) -> PolicyInput {
        .init(settings: settings ?? active, freshness: freshness,
              snapshot: BatterySnapshot(sampledAt: Date(timeIntervalSince1970: 0),
                  source: source, presence: .present, powerSource: power,
                  chargePercent: soc, isCharging: charging, adapterConnection: connection), sleeping: sleeping)
    }
    func testMaintainAndDischargeAreDifferent() {
        let maintain = PolicySettings(enabled: true, limits: active.limits)
        XCTAssertEqual(PolicyEngine.evaluate(input(settings: maintain)).intent, .inhibitCharging)
        XCTAssertEqual(PolicyEngine.evaluate(input()).intent, .forceDischarge)
        XCTAssertEqual(PolicyEngine.evaluate(input(80)).intent, .inhibitCharging)
        XCTAssertEqual(PolicyEngine.evaluate(input(80.001)).intent, .forceDischarge)
    }
    func testConnectedBatterySupplyRequiresOwnership() {
        let external = input(power: .battery)
        XCTAssertEqual(PolicyEngine.evaluate(external).reason, .unownedBatterySupply)
        XCTAssertEqual(PolicyEngine.evaluate(external).intent, .none)
        let start = PolicyEngine.evaluate(input())
        let continued = PolicyEngine.evaluate(external, memory: start.nextMemory)
        XCTAssertEqual(continued.intent, .forceDischarge)
        XCTAssertEqual(continued.reason, .dischargeContinuing)
        XCTAssertFalse(continued.executionAuthorized)
    }
    func testTargetRestoreAndHold() {
        let start = PolicyEngine.evaluate(input(95))
        let reached = PolicyEngine.evaluate(input(80, power: .battery), memory: start.nextMemory)
        XCTAssertEqual(reached.state, .restorePending)
        XCTAssertEqual(reached.reason, .dischargeTargetReached)
        XCTAssertEqual(reached.intent, .restoreAdapter)
        let waiting = PolicyEngine.evaluate(input(79, power: .battery), memory: reached.nextMemory)
        XCTAssertEqual(waiting.intent, .restoreAdapter)
        let restored = PolicyEngine.evaluate(input(79), memory: waiting.nextMemory)
        XCTAssertEqual(restored.intent, .inhibitCharging)
        XCTAssertEqual(restored.nextMemory.latch, .holding)
    }
    func testRestoreBeforeAllowAtLowSOC() {
        let start = PolicyEngine.evaluate(input())
        let restore = PolicyEngine.evaluate(input(10, power: .battery), memory: start.nextMemory)
        XCTAssertEqual(restore.intent, .restoreAdapter)
        let next = PolicyEngine.evaluate(input(10), memory: restore.nextMemory)
        XCTAssertEqual(next.intent, .allowCharging)
    }
    func testInterruptedDischargeRequestsSimulatedRestore() {
        let start = PolicyEngine.evaluate(input())
        let disabled = PolicySettings.defaults()
        for value in [input(settings: disabled), input(sleeping: true),
                      input(freshness: .stale), input(connection: .unknown),
                      input(power: .battery, connection: .disconnected),
                      input(power: .battery, charging: true),
                      .init(settings: active, freshness: .unavailable, snapshot: nil)] {
            let d = PolicyEngine.evaluate(value, memory: start.nextMemory)
            XCTAssertEqual(d.intent, .restoreAdapter)
            XCTAssertEqual(d.reason, .dischargeInterrupted)
            XCTAssertEqual(d.nextMemory.latch, .restoringAdapter)
            XCTAssertFalse(d.executionAuthorized)
        }
    }
    func testSettingsChangeRestoresBeforeReevaluation() {
        let start = PolicyEngine.evaluate(input())
        let maintain = PolicySettings(enabled: true, limits: active.limits)
        let d = PolicyEngine.evaluate(input(settings: maintain), memory: start.nextMemory)
        XCTAssertEqual(d.reason, .dischargeSettingsChanged)
        XCTAssertEqual(d.intent, .restoreAdapter)
        XCTAssertEqual(PolicyEngine.evaluate(input(settings: maintain), memory: d.nextMemory).intent, .inhibitCharging)
    }
    func testUnknownAndDisconnectedNeverStartDischarge() {
        for value in [input(connection: .unknown), input(connection: .disconnected),
                      input(power: .battery, connection: .disconnected), input(power: .battery, connection: .unknown)] {
            XCTAssertEqual(PolicyEngine.evaluate(value).intent, .none)
        }
    }
    func testRealSourceNeverInheritsMockOwnership() {
        let start = PolicyEngine.evaluate(input())
        let restore = PolicyEngine.evaluate(input(80, power: .battery), memory: start.nextMemory)
        for memory in [PolicyMemory(), start.nextMemory, restore.nextMemory] {
            for power in [PowerSource.adapter, .battery] {
                let d = PolicyEngine.evaluate(input(source: .ioPowerSources, power: power), memory: memory)
                XCTAssertEqual(d.intent, .none)
                XCTAssertEqual(d.nextMemory, PolicyMemory())
                XCTAssertFalse(d.executionAuthorized)
            }
        }
    }
    func testRestorePendingDoesNotRestartImmediately() {
        let start = PolicyEngine.evaluate(input())
        let restore = PolicyEngine.evaluate(input(sleeping: true), memory: start.nextMemory)
        let waiting = PolicyEngine.evaluate(input(freshness: .stale), memory: restore.nextMemory)
        XCTAssertEqual(waiting.intent, .restoreAdapter)
        let next = PolicyEngine.evaluate(input(), memory: waiting.nextMemory)
        XCTAssertEqual(next.intent, .inhibitCharging)
        XCTAssertEqual(next.nextMemory.latch, .holding)
        XCTAssertFalse(next.executionAuthorized)
    }
    func testMockConnectionIndependentOfPower() {
        let mock = MockBatteryReader(scenario: .pluggedDischarging).snapshot()
        XCTAssertEqual(mock.adapterConnection, .connected)
        XCTAssertEqual(mock.powerSource, .battery)
        XCTAssertEqual(MockBatteryReader(scenario: .discharging).snapshot().adapterConnection, .disconnected)
        XCTAssertEqual(MockBatteryReader(scenario: .absent).snapshot().adapterConnection, .unknown)
        XCTAssertEqual(BatterySnapshot(sampledAt: Date(), source: .ioPowerSources, presence: .present,
                                      powerSource: .adapter).adapterConnection, .unknown)
    }
}

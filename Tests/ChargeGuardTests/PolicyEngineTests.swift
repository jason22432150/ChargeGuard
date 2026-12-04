import Foundation
import XCTest
import ChargeGuardCore

final class PolicyEngineTests: XCTestCase {
    let active = PolicySettings(enabled: true, limits: PolicySettings.defaults().limits)
    let date = Date(timeIntervalSince1970: 0)

    func snapshot(source: ReadingSource = .mock, presence: BatteryPresence = .present,
                  power: PowerSource = .adapter, soc: Double? = 60, charging: Bool? = true) -> BatterySnapshot {
        BatterySnapshot(sampledAt: date, source: source, presence: presence,
                        powerSource: power, chargePercent: soc, isCharging: charging,
                        adapterConnection: power == .adapter ? .connected : power == .battery ? .disconnected : .unknown)
    }

    func check(_ snapshot: BatterySnapshot?, freshness: Freshness = .fresh, sleeping: Bool = false,
               settings: PolicySettings? = nil, state: PolicyState, reason: PolicyReason,
               file: StaticString = #filePath, line: UInt = #line) {
        let input = PolicyInput(settings: settings ?? active, freshness: freshness,
                                snapshot: snapshot, sleeping: sleeping)
        let decision = PolicyEngine.preflight(input)
        XCTAssertEqual(decision.state, state, file: file, line: line)
        XCTAssertEqual(decision.reason, reason, file: file, line: line)
        XCTAssertEqual(decision.intent, .none, file: file, line: line)
        XCTAssertFalse(decision.executionAuthorized, file: file, line: line)
        XCTAssertEqual(decision, PolicyEngine.preflight(input), file: file, line: line)
    }

    func testDefaultDisabledTakesPrecedence() {
        check(nil, freshness: .stale, sleeping: true, settings: .defaults(),
              state: .systemManaged, reason: .disabled)
    }
    func testInvalidOrMissingSample() {
        check(nil, state: .blocked, reason: .noSnapshot)
        check(snapshot(), freshness: .unavailable, state: .blocked, reason: .noSnapshot)
        check(snapshot(), freshness: .stale, state: .blocked, reason: .staleSnapshot)
        check(snapshot(), sleeping: true, state: .blocked, reason: .sleeping)
        check(snapshot(source: .unsupported), state: .blocked, reason: .unsupportedSource)
    }
    func testInvalidTelemetry() {
        check(snapshot(presence: .absent), state: .blocked, reason: .noInternalBattery)
        check(snapshot(presence: .unknown), state: .blocked, reason: .batteryPresenceUnknown)
        let invalidValues: [Double?] = [nil, -1, 101, .nan, .infinity]
        for soc in invalidValues {
            check(snapshot(soc: soc), state: .blocked, reason: .invalidChargePercent)
        }
        check(snapshot(power: .unknown), state: .blocked, reason: .unknownPowerSource)
        check(snapshot(charging: nil), state: .blocked, reason: .unknownChargingState)
        check(snapshot(power: .battery, charging: true), state: .blocked, reason: .inconsistentPowerState)
    }
    func testRealAndUnpluggedRemainReadOnly() {
        check(snapshot(source: .ioPowerSources), state: .monitorOnly, reason: .hardwareControlUnavailable)
        check(snapshot(power: .battery, charging: false), state: .monitorOnly, reason: .onBattery)
        check(snapshot(source: .ioPowerSources, power: .battery, charging: false),
              state: .monitorOnly, reason: .onBattery)
    }
    func testValidMockReadyButNeverWrites() {
        for soc in [0.0, 25, 60, 80, 100] {
            for charging in [true, false] {
                check(snapshot(soc: soc, charging: charging), state: .readyForEvaluation, reason: .simulationReady)
            }
        }
    }
    func testDecisionJSON() throws {
        let value = PolicyEngine.preflight(.init(settings: active, freshness: .fresh, snapshot: snapshot()))
        let data = try JSONEncoder().encode(value)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["state"] as? String, "readyForEvaluation")
        XCTAssertEqual(json["intent"] as? String, "none")
        XCTAssertEqual(json["executionAuthorized"] as? Bool, false)
    }
}

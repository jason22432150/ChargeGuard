import Foundation
import ChargeGuardCore

public struct MockBatteryReader: BatteryReading {
    public enum Scenario: String, CaseIterable {
        case charging, holding, discharging, pluggedDischarging, absent, invalid
    }
    public let scenario: Scenario
    public init(scenario: Scenario) { self.scenario = scenario }

    public func snapshot() -> BatterySnapshot {
        let entries: [RawPowerSource]
        switch scenario {
        case .charging:
            entries = [.init(isInternal: true, isPresent: true, powerSource: .adapter,
                             current: 60, maximum: 100, charging: true, fullMinutes: 45, systemHealth: .good, adapterConnection: .connected)]
        case .holding:
            entries = [.init(isInternal: true, isPresent: true, powerSource: .adapter,
                             current: 80, maximum: 100, charging: false, adapterConnection: .connected)]
        case .discharging:
            entries = [.init(isInternal: true, isPresent: true, powerSource: .battery,
                             current: 40, maximum: 100, charging: false, emptyMinutes: 120, adapterConnection: .disconnected)]
        case .pluggedDischarging:
            entries = [.init(isInternal: true, isPresent: true, powerSource: .battery,
                             current: 90, maximum: 100, charging: false, emptyMinutes: 120,
                             adapterConnection: .connected)]
        case .absent:
            entries = []
        case .invalid:
            entries = [.init(isInternal: true, isPresent: true, current: -1, maximum: 0)]
        }
        let basic = PowerSourceParser.parse(entries, at: Date(), source: .mock)
        guard basic.presence == .present, scenario != .invalid else { return basic }
        let mA = scenario == .charging ? 2000 : (scenario == .discharging || scenario == .pluggedDischarging) ? -1000 : 0
        let data: [String: Any] = [
            "DesignCapacity": 6000, "AppleRawMaxCapacity": 4800,
            "AppleRawCurrentCapacity": Int((basic.chargePercent ?? 0) * 48),
            "NominalChargeCapacity": 4900, "CycleCount": 250,
            "Temperature": 3079, "Voltage": 12000, "InstantAmperage": mA
        ]
        let details = BatteryDetailsParser.parse([RegistryLayer(path: "mock", values: data)],
                                                at: basic.sampledAt, basic: basic)
        return BatterySnapshot(sampledAt: basic.sampledAt, source: basic.source,
            presence: basic.presence, powerSource: basic.powerSource, chargePercent: basic.chargePercent,
            isCharging: basic.isCharging, minutesToEmpty: basic.minutesToEmpty,
            minutesToFull: basic.minutesToFull, details: details, systemHealth: basic.systemHealth, adapterConnection: basic.adapterConnection)
    }
}

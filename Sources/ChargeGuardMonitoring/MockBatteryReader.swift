import Foundation
import ChargeGuardCore

public struct MockBatteryReader: BatteryReading {
    public enum Scenario: String, CaseIterable {
        case charging, holding, discharging, absent, invalid
    }
    public let scenario: Scenario
    public init(scenario: Scenario) { self.scenario = scenario }

    public func snapshot() -> BatterySnapshot {
        let entries: [RawPowerSource]
        switch scenario {
        case .charging:
            entries = [.init(isInternal: true, isPresent: true, powerSource: .adapter,
                             current: 60, maximum: 100, charging: true, fullMinutes: 45)]
        case .holding:
            entries = [.init(isInternal: true, isPresent: true, powerSource: .adapter,
                             current: 80, maximum: 100, charging: false)]
        case .discharging:
            entries = [.init(isInternal: true, isPresent: true, powerSource: .battery,
                             current: 40, maximum: 100, charging: false, emptyMinutes: 120)]
        case .absent:
            entries = []
        case .invalid:
            entries = [.init(isInternal: true, isPresent: true, current: -1, maximum: 0)]
        }
        return PowerSourceParser.parse(entries, at: Date(), source: .mock)
    }
}

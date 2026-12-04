import Foundation
import CoreFoundation
import ChargeGuardCore

// A small, typed boundary independent of IOKit. Values are ratios, not mAh.
struct RawPowerSource {
    var isInternal: Bool?
    var isPresent: Bool?
    var powerSource: PowerSource = .unknown
    var current: Int?
    var maximum: Int?
    var charging: Bool?
    var emptyMinutes: Int?
    var fullMinutes: Int?
    var systemHealth: SystemBatteryHealth?
    var adapterConnection: AdapterConnection = .unknown
}

enum PowerSourceParser {
    static func parse(_ entries: [RawPowerSource], at date: Date,
                      source: ReadingSource) -> BatterySnapshot {
        let internalEntries = entries.filter { $0.isInternal == true }
        let present = internalEntries.filter { $0.isPresent == true }
        let uncertain = entries.contains { $0.isInternal == nil }
            || internalEntries.contains { $0.isPresent == nil }

        guard present.count == 1, !uncertain, let item = present.first else {
            return BatterySnapshot(sampledAt: date, source: source,
                presence: present.isEmpty && !uncertain ? .absent : .unknown)
        }
        return BatterySnapshot(sampledAt: date, source: source, presence: .present,
            powerSource: item.powerSource,
            chargePercent: BatterySnapshot.percentage(current: item.current, maximum: item.maximum),
            isCharging: item.charging, minutesToEmpty: item.emptyMinutes, minutesToFull: item.fullMinutes,
            systemHealth: item.systemHealth, adapterConnection: item.adapterConnection)
    }

    static func integer(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let result = Int(exactly: n.doubleValue) else { return nil }
        return result
    }

    static func boolean(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }
}

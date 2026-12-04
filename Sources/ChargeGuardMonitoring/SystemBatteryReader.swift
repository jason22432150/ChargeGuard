import Foundation
import ChargeGuardCore
#if os(macOS)
import IOKit.ps
#endif

public struct SystemBatteryReader: BatteryReading {
    public init() {}

    public func snapshot() -> BatterySnapshot {
        #if os(macOS)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [AnyObject] else {
            return BatterySnapshot(sampledAt: Date(), source: .ioPowerSources, presence: .unknown)
        }
        let entries = list.map { handle -> RawPowerSource in
            guard let data = IOPSGetPowerSourceDescription(info, handle)?.takeUnretainedValue() as? [String: Any] else {
                return RawPowerSource(isInternal: nil, isPresent: nil)
            }
            let type = data[kIOPSTypeKey] as? String
            let state = data[kIOPSPowerSourceStateKey] as? String
            let power: PowerSource
            switch state {
            case kIOPSACPowerValue: power = .adapter
            case kIOPSBatteryPowerValue: power = .battery
            default: power = .unknown
            }
            return RawPowerSource(
                isInternal: type.map { $0 == kIOPSInternalBatteryType },
                isPresent: PowerSourceParser.boolean(data[kIOPSIsPresentKey]),
                powerSource: power,
                current: PowerSourceParser.integer(data[kIOPSCurrentCapacityKey]),
                maximum: PowerSourceParser.integer(data[kIOPSMaxCapacityKey]),
                charging: PowerSourceParser.boolean(data[kIOPSIsChargingKey]),
                emptyMinutes: PowerSourceParser.integer(data[kIOPSTimeToEmptyKey]),
                fullMinutes: PowerSourceParser.integer(data[kIOPSTimeToFullChargeKey]),
                systemHealth: SystemBatteryHealth.parse(data[kIOPSBatteryHealthKey] as? String)
            )
        }
        let basic = PowerSourceParser.parse(entries, at: Date(), source: .ioPowerSources)
        guard let details = RegistryBatteryReader.read(basic: basic) else { return basic }
        return BatterySnapshot(sampledAt: basic.sampledAt, source: basic.source,
            presence: basic.presence, powerSource: basic.powerSource, chargePercent: basic.chargePercent,
            isCharging: basic.isCharging, minutesToEmpty: basic.minutesToEmpty,
            minutesToFull: basic.minutesToFull, details: details, systemHealth: basic.systemHealth, adapterConnection: basic.adapterConnection)
        #else
        return BatterySnapshot(sampledAt: Date(), source: .unsupported, presence: .unknown)
        #endif
    }
}

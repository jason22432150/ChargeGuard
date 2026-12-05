import Foundation

// Sanitized diagnostic candidates from the same battery observation.
// All fields remain unverified; no raw registry dictionaries or control input.
// The surrounding ReadOnlyPresentation expires these with the battery window.
public struct BatteryDetailPresentation: Encodable, Sendable {
    public let currentCapacity: BatteryMetric?
    public let designCapacity: BatteryMetric?
    public let fullChargeCapacity: BatteryMetric?
    public let nominalCapacity: BatteryMetric?
    public let estimatedCapacityHealth: BatteryMetric?
    public let cycleCount: BatteryMetric?
    public let voltage: BatteryMetric?
    public let current: BatteryMetric?
    public let estimatedBatteryPower: BatteryMetric?
    public let physicallyVerified = false

    internal static func observe(_ snapshot: BatterySnapshot) -> Self? {
        guard snapshot.source == .ioPowerSources, snapshot.presence == .present,
              let d = snapshot.details, d.verification == "diagnostic-unverified",
              snapshot.sampledAt.timeIntervalSince1970.isFinite,
              d.sampledAt.timeIntervalSince1970.isFinite,
              d.sampledAt >= snapshot.sampledAt,
              d.sampledAt.timeIntervalSince(snapshot.sampledAt) < ThermalSamplingSession.requestTimeout else { return nil }
        let layers = ["AppleSmartBattery", "AppleSmartBattery.BatteryData", "AppleSmartBatteryPack.BatteryData"]
        func checked(_ m: BatteryMetric?, keys: [String], unit: String,
                     range: ClosedRange<Double>) -> BatteryMetric? {
            guard let m, m.unit == unit, m.value.isFinite, range.contains(m.value),
                  m.value.rounded(.towardZero) == m.value,
                  layers.contains(where: { layer in keys.contains(where: { m.source == layer + "." + $0 }) })
                  else { return nil }
            return m
        }
        let capacity = checked(d.currentCapacity, keys: ["AppleRawCurrentCapacity", "RemainingCapacity"],
                               unit: "mAh", range: 0...50000)
        let design = checked(d.designCapacity, keys: ["DesignCapacity"], unit: "mAh", range: 101...50000)
        let full = checked(d.fullChargeCapacity, keys: ["AppleRawMaxCapacity", "FullChargeCapacity"],
                           unit: "mAh", range: 101...50000)
        let nominal = checked(d.nominalCapacity, keys: ["NominalChargeCapacity"], unit: "mAh", range: 101...50000)
        let cycles = checked(d.cycleCount, keys: ["CycleCount"], unit: "cycles", range: 0...100000)
        let voltage = checked(d.voltage, keys: ["Voltage"], unit: "mV", range: 1000...30000)
        let current = checked(d.current, keys: ["InstantAmperage", "Amperage"], unit: "mA", range: -50000...50000)
        var ratio: BatteryMetric?
        if let full, let design, full.value <= design.value * 1.5 {
            ratio = .init(value: full.value / design.value * 100, unit: "%", source: full.source + " / " + design.source)
        }
        var power: BatteryMetric?
        if let voltage, let current {
            let consistent = (snapshot.powerSource == .battery && snapshot.isCharging == false && current.value < 0)
                || (snapshot.powerSource == .adapter && snapshot.isCharging == true && current.value > 0)
                || (snapshot.powerSource == .adapter && snapshot.isCharging == false && current.value == 0)
            if consistent {
                power = .init(value: voltage.value * current.value / 1_000_000, unit: "W",
                              source: voltage.source + " * " + current.source)
            }
        }
        guard [capacity, design, full, nominal, cycles, voltage, current, ratio, power].contains(where: { $0 != nil })
            else { return nil }
        return .init(currentCapacity: capacity, designCapacity: design, fullChargeCapacity: full,
                     nominalCapacity: nominal, estimatedCapacityHealth: ratio, cycleCount: cycles,
                     voltage: voltage, current: current, estimatedBatteryPower: power)
    }
}

public enum BatteryPanelEstimate: Equatable, Sendable {
    case untilFull(Int), untilEmpty(Int), externalPower, unavailable

    public static func evaluate(_ value: ReadOnlyPresentation?) -> Self {
        guard let value, value.phase == .observed, value.source == .ioPowerSources,
              value.presence == .present else { return .unavailable }
        if value.powerSource == .adapter && value.isCharging == false { return .externalPower }
        if value.powerSource == .adapter && value.isCharging == true,
           let minutes = value.minutesToFull, (0...10080).contains(minutes) { return .untilFull(minutes) }
        if value.powerSource == .battery && value.isCharging == false,
           let minutes = value.minutesToEmpty, (0...10080).contains(minutes) { return .untilEmpty(minutes) }
        return .unavailable
    }
}

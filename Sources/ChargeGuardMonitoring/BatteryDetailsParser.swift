import Foundation
import CoreFoundation
import ChargeGuardCore

struct RegistryLayer {
    let path: String
    let values: [String: Any]
}

enum BatteryDetailsParser {
    // Avoid Double conversion of unsigned 64-bit two's-complement currents.
    static func integer(_ value: Any?, signedCurrent: Bool = false) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        if let result = Int64(n.stringValue) { return result }
        if signedCurrent, let bits = UInt64(n.stringValue) {
            return Int64(bitPattern: bits)
        }
        return nil
    }

    static func parse(_ layers: [RegistryLayer], at date: Date, basic: BatterySnapshot) -> BatteryDetails {
        func metric(_ keys: [String], range: ClosedRange<Int64>, unit: String,
                    scale: Double = 1, signedCurrent: Bool = false) -> BatteryMetric? {
            // First valid value in key preference then location preference.
            for key in keys {
                for layer in layers {
                    guard let v = integer(layer.values[key], signedCurrent: signedCurrent),
                          range.contains(v) else { continue }
                    return BatteryMetric(value: Double(v) / scale, unit: unit,
                                         source: layer.path + "." + key)
                }
            }
            return nil
        }
        // Never use normalized CurrentCapacity / MaxCapacity as mAh.
        let currentCapacity = metric(["AppleRawCurrentCapacity", "RemainingCapacity"],
                                     range: 0...50000, unit: "mAh")
        let design = metric(["DesignCapacity"], range: 101...50000, unit: "mAh")
        let full = metric(["AppleRawMaxCapacity", "FullChargeCapacity"],
                          range: 101...50000, unit: "mAh")
        let nominal = metric(["NominalChargeCapacity"], range: 101...50000, unit: "mAh")
        var health: BatteryMetric?
        if let design, let full, full.value <= design.value * 1.5 {
            health = BatteryMetric(value: full.value / design.value * 100, unit: "%",
                                   source: full.source + " / " + design.source)
        }
        let cycles = metric(["CycleCount"], range: 0...100000, unit: "cycles")
        // Observed centi-Celsius encoding, not an Apple public unit contract.
        // Zero/implausible values are omitted; no Kelvin guessing.
        let temperature = metric(["Temperature"], range: 1...9000, unit: "C", scale: 100)
        let voltage = metric(["Voltage"], range: 1000...30000, unit: "mV")
        let current = metric(["InstantAmperage", "Amperage"], range: -50000...50000,
                             unit: "mA", signedCurrent: true)
        var power: BatteryMetric?
        // Do not derive watts when current contradicts observed charging/source state.
        // Even consistent readings can be stale; all values remain diagnostic.
        if let voltage, let current {
            let consistent = (basic.powerSource == .battery && basic.isCharging == false && current.value < 0)
                || (basic.powerSource == .adapter && basic.isCharging == true && current.value > 0)
                || (basic.powerSource == .adapter && basic.isCharging == false && current.value == 0)
            if consistent {
                power = BatteryMetric(value: voltage.value * current.value / 1_000_000,
                                      unit: "W", source: voltage.source + " * " + current.source)
            }
        }
        return BatteryDetails(sampledAt: date, currentCapacity: currentCapacity,
            designCapacity: design, fullChargeCapacity: full, nominalCapacity: nominal,
            estimatedCapacityHealth: health, cycleCount: cycles, temperature: temperature,
            voltage: voltage, current: current, estimatedBatteryPower: power)
    }
}

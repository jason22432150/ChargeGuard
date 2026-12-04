import Foundation
import ChargeGuardCore
#if os(macOS)
import IOKit

enum RegistryBatteryReader {
    private static let keys = ["AppleRawCurrentCapacity", "RemainingCapacity", "DesignCapacity",
        "AppleRawMaxCapacity", "FullChargeCapacity", "NominalChargeCapacity", "CycleCount",
        "Temperature", "Voltage", "InstantAmperage", "Amperage"]

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func layer(_ entry: io_registry_entry_t, path: String) -> RegistryLayer {
        var values: [String: Any] = [:]
        for key in keys { values[key] = property(entry, key) }
        return RegistryLayer(path: path, values: values)
    }

    private static func nested(_ entry: io_registry_entry_t, path: String) -> RegistryLayer {
        let raw = property(entry, "BatteryData") as? [String: Any] ?? [:]
        return RegistryLayer(path: path, values: raw.filter { keys.contains($0.key) })
    }

    static func read(basic: BatterySnapshot) -> BatteryDetails? {
        guard basic.presence == .present else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                IOServiceMatching("AppleSmartBattery"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        let battery = IOIteratorNext(iterator)
        guard battery != 0 else { return nil }
        defer { IOObjectRelease(battery) }
        let extra = IOIteratorNext(iterator)
        guard extra == 0 else {
            IOObjectRelease(extra)
            return nil
        }

        var layers = [layer(battery, path: "AppleSmartBattery"),
                      nested(battery, path: "AppleSmartBattery.BatteryData")]
        // Only use an unambiguous direct pack child of this battery.
        var children: io_iterator_t = 0
        if IORegistryEntryGetChildIterator(battery, kIOServicePlane, &children) == KERN_SUCCESS {
            defer { IOObjectRelease(children) }
            var packLayers: [RegistryLayer] = []
            var packCount = 0
            while true {
                let child = IOIteratorNext(children)
                guard child != 0 else { break }
                defer { IOObjectRelease(child) }
                if IOObjectConformsTo(child, "AppleSmartBatteryPack") != 0 {
                    packCount += 1
                    if packCount == 1 {
                        packLayers = [nested(child, path: "AppleSmartBatteryPack.BatteryData")]
                    }
                }
            }
            if packCount == 1 { layers += packLayers }
        }
        return BatteryDetailsParser.parse(layers, at: Date(), basic: basic)
    }
}
#endif

#if os(macOS)
import IOKit
#endif

public enum SMCServiceDiscovery {
    // Discover the registered service only. No IOServiceOpen, IOConnect
    // methods, registry property mutation, or private driver ABI is used.
    // At most two returned objects are inspected; ambiguity is reported.
    public static func status() -> SMCServiceStatus {
        #if os(macOS)
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                IOServiceMatching("AppleSMC"), &iterator) == KERN_SUCCESS else {
            return .unavailable
        }
        guard iterator != 0 else { return .unavailable }
        defer { IOObjectRelease(iterator) }
        let first = IOIteratorNext(iterator)
        guard first != 0 else { return .absent }
        defer { IOObjectRelease(first) }
        let second = IOIteratorNext(iterator)
        guard second != 0 else { return .present }
        IOObjectRelease(second)
        return .ambiguous
        #else
        return .unsupported
        #endif
    }
}

import Foundation
import ChargeGuardCore
#if os(macOS)
import Darwin
#endif

public enum HostIdentityReader {
    public static func read() -> HostIdentity {
        #if arch(arm64)
        let process: Architecture = .arm64
        #elseif arch(x86_64)
        let process: Architecture = .x86_64
        #else
        let process: Architecture = .unknown
        #endif
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let versionString = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        #if os(macOS)
        return HostIdentity(platform: .macOS, osVersion: versionString,
            osBuild: string("kern.osversion"), model: string("hw.model"),
            processArchitecture: process, arm64Available: flag("hw.optional.arm64"),
            translated: flag("sysctl.proc_translated"))
        #else
        return HostIdentity(platform: .unsupported, osVersion: versionString,
            processArchitecture: process, arm64Available: nil, translated: nil)
        #endif
    }

    #if os(macOS)
    private static func flag(_ name: String) -> Bool? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let result = sysctlbyname(name, &value, &size, nil, 0)
        // On Intel these optional flags may be absent. Do not infer unsupported
        // from an arbitrary sysctl failure; absence is treated as false only
        // for an explicitly absent key.
        if result != 0 { return errno == ENOENT ? false : nil }
        guard size == MemoryLayout<Int32>.size, value == 0 || value == 1 else { return nil }
        return value == 1
    }

    private static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, (2...256).contains(size) else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let result = buffer.withUnsafeMutableBytes { bytes in
            sysctlbyname(name, bytes.baseAddress, &size, nil, 0)
        }
        guard result == 0, size > 1, size <= buffer.count,
              let end = buffer.prefix(size).firstIndex(of: 0), end > 0,
              let value = String(bytes: buffer.prefix(end), encoding: .utf8),
              value.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return value
    }
    #endif
}

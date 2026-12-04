import Foundation
import ChargeGuardCore
import ChargeGuardMonitoring
#if os(macOS)
import Darwin
#else
import Glibc
#endif

let args = Array(CommandLine.arguments.dropFirst())
if args == ["--help"] {
    print("Usage: chargeguard-cli [--mock charging|holding|discharging|absent|invalid]")
    print("Read-only JSON snapshot; null or omitted optional values are unavailable.")
    exit(0)
}
let reading: BatteryReading
if args.isEmpty {
    reading = SystemBatteryReader()
} else if args.count == 2, args[0] == "--mock",
          let scenario = MockBatteryReader.Scenario(rawValue: args[1]) {
    reading = MockBatteryReader(scenario: scenario)
} else {
    FileHandle.standardError.write(Data("Invalid arguments. Use --help.\n".utf8))
    exit(2)
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
encoder.dateEncodingStrategy = .iso8601
do {
    let snapshot = reading.snapshot()
    let data = try encoder.encode(snapshot)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
} catch {
    FileHandle.standardError.write(Data("Unable to encode battery snapshot.\n".utf8))
    exit(1)
}

import Foundation
import Dispatch
import ChargeGuardCore
import ChargeGuardMonitoring
import ChargeGuardHardware
#if os(macOS)
import Darwin
#else
import Glibc
#endif

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

let args = Array(CommandLine.arguments.dropFirst())
if args == ["--help"] {
    print("Usage: chargeguard-cli [--mock charging|holding|discharging|pluggedDischarging|absent|invalid] [--watch [--interval 1...300] [--count 1...100000] [--log-events]] | --diagnose [--mock SCENARIO]")
    print("       chargeguard-cli --magsafe-diagnose")
    print("       chargeguard-cli --magsafe-preview --mock")
    print("       chargeguard-cli --notification-preview --mock")
    print("       chargeguard-cli --watch --thermal [--interval 1...300] [--count 1...100000]")
    print("       chargeguard-cli --thermal-sample")
    print("       chargeguard-cli --thermal-diagnose [--mock]")
    print("       chargeguard-cli --hardware-acceptance")
    print("       chargeguard-cli --firmware-diagnose")
    print("       chargeguard-cli --controller-diagnose")
    print("       chargeguard-cli --intel-diagnose")
    print("       chargeguard-cli --apple-silicon-diagnose")
    print("       chargeguard-cli --smc-diagnose [--mock]")
    print("       chargeguard-cli --hardware [--mock SCENARIO]")
    print("       chargeguard-cli --simulate list|all|SCENARIO")
    print("Read-only JSON snapshot; --watch emits one JSON object per line. Ctrl-C stops monitoring.")
    exit(0)
}
// Exclusive read-only controller conflict inventory; never enumerates third-party processes.
if args.first == "--controller-diagnose" {
    guard args == ["--controller-diagnose"] else { fail("Usage: --controller-diagnose") }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(ControllerConflictDiagnostics.collect()) + Data("\n".utf8))
        exit(0)
    } catch { fail("Unable to output controller conflict report.", code: 1) }
}
// Exclusive, allowlisted System Profiler firmware inventory. No raw output is emitted.
if args.first == "--firmware-diagnose" {
    guard args == ["--firmware-diagnose"] else { fail("Usage: --firmware-diagnose") }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
        let report = FirmwareDiagnosticReport.collect()
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data("\n".utf8))
        exit(0)
    } catch { fail("Unable to output firmware diagnostic report.", code: 1) }
}
// Read-only port catalog or explicitly simulated LED preference.
if args.first == "--magsafe-diagnose" || args.first == "--magsafe-preview" {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
        let data: Data
        if args == ["--magsafe-diagnose"] {
            data = try encoder.encode(MagSafeDiagnostics.system())
        } else if args == ["--magsafe-preview", "--mock"] {
            let settings = PolicySettings(enabled: true, limits: PolicySettings.defaults().limits)
            let reports = [79.0, 80, 85].map { soc in
                MagSafePreview.evaluate(snapshot: .init(sampledAt: Date(timeIntervalSince1970: 0),
                    source: .mock, presence: .present, powerSource: .adapter, chargePercent: soc,
                    isCharging: false, adapterConnection: .connected), freshness: .fresh,
                    settings: settings, mode: .greenAtOrAboveLimit, cable: .magSafe3, simulationAllowed: true)
            }
            data = try encoder.encode(reports)
        } else { fail("Usage: --magsafe-diagnose or --magsafe-preview --mock") }
        try FileHandle.standardOutput.write(contentsOf: data + Data("\n".utf8))
        exit(0)
    } catch { fail("Unable to output MagSafe report.", code: 1) }
}
// Deterministic notification decisions only, never calls UserNotifications.
if args.first == "--notification-preview" {
    guard args == ["--notification-preview", "--mock"] else { fail("Usage: --notification-preview --mock") }
    do {
        let c = try NotificationCoordinator(timeZone: TimeZone(secondsFromGMT: 0)!, simulationAllowed: true)
        let prefs = NotificationPreferences(enabled: true)
        let start = Date(timeIntervalSince1970: 1735775990)
        var reports = [c.evaluate([.chargingOverheat, .criticalBattery], preferences: prefs, now: 0, wall: start)]
        try c.muteThermalToday(now: 1, wall: start.addingTimeInterval(1))
        reports.append(c.evaluate([.dischargingOverheat], preferences: prefs, now: 2, wall: start.addingTimeInterval(2)))
        reports.append(c.evaluate([.chargingOverheat, .controlReviewRequired], preferences: prefs,
                                  now: 300, wall: start.addingTimeInterval(300)))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(reports) + Data("\n".utf8))
        exit(0)
    } catch { fail("Unable to output notification preview.", code: 1) }
}
// Single bounded observation window; no background polling or control.
if args.first == "--thermal-sample" {
    guard args == ["--thermal-sample"] else { fail("Usage: --thermal-sample") }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
        let sampler = try RegistryThermalSampler()
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(sampler.poll()) + Data("\n".utf8))
        exit(0)
    } catch { fail("Unable to output thermal sample.", code: 1) }
}
// Exclusive thermal provenance inventory. Mock never reads real sensors.
if args.first == "--thermal-diagnose" {
    guard args == ["--thermal-diagnose"] || args == ["--thermal-diagnose", "--mock"] else {
        fail("Usage: --thermal-diagnose [--mock]")
    }
    let report = args.count == 2 ? ThermalDiagnostics.fixture() : ThermalDiagnostics.system()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data("\n".utf8))
        exit(0)
    } catch { fail("Unable to output thermal diagnostic report.", code: 1) }
}
// Exclusive unified hardware acceptance inventory. No control path.
if args.first == "--hardware-acceptance" {
    guard args == ["--hardware-acceptance"] else { fail("Usage: --hardware-acceptance") }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(HardwareAcceptance.collect()) + Data("\n".utf8))
        exit(0)
    } catch { fail("Unable to output hardware acceptance inventory.", code: 1) }
}
// Exclusive Intel research diagnostics, safe on all hosts.
if args.first == "--intel-diagnose" {
    guard args == ["--intel-diagnose"] else { fail("Usage: --intel-diagnose") }
    var backend = IntelBackend()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
        let report = try backend.diagnose(now: ProcessInfo.processInfo.systemUptime)
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data("\n".utf8))
        exit(0)
    } catch { fail("Unable to output Intel diagnostic report.", code: 1) }
}
// Exclusive Apple Silicon research diagnostics, also safe on other hosts.
if args.first == "--apple-silicon-diagnose" {
    guard args == ["--apple-silicon-diagnose"] else { fail("Usage: --apple-silicon-diagnose") }
    var backend = AppleSiliconBackend()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    do {
        let report = try backend.diagnose(now: ProcessInfo.processInfo.systemUptime)
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data("\n".utf8))
        exit(0)
    } catch { fail("Unable to output Apple Silicon diagnostic report.", code: 1) }
}
// Exclusive diagnostic entry point. Mock never calls native discovery.
if args.first == "--smc-diagnose" {
    guard args == ["--smc-diagnose"] || args == ["--smc-diagnose", "--mock"] else {
        fail("Usage: --smc-diagnose [--mock]")
    }
    let report = args.count == 2 ? SMCReadOnlyClient.fixture() : SMCReadOnlyClient.system()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data("\n".utf8))
        exit(0)
    } catch { fail("Unable to output SMC diagnostic report.", code: 1) }
}
// Exclusive mock-only entry point. Never instantiate a system reader in this path.
if args.first == "--simulate" {
    guard args.count == 2 else { fail("Usage: --simulate list|all|SCENARIO") }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        if args[1] == "list" {
            try FileHandle.standardOutput.write(contentsOf: encoder.encode(SimulationScenario.allCases) + Data("\n".utf8))
            exit(0)
        }
        let scenarios: [SimulationScenario]
        if args[1] == "all" { scenarios = SimulationScenario.allCases }
        else if let scenario = SimulationScenario(rawValue: args[1]) { scenarios = [scenario] }
        else { fail("Unknown simulation scenario") }
        let reports = scenarios.map(ScenarioRunner.run)
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(reports) + Data("\n".utf8))
        exit(reports.allSatisfy { $0.passed } ? 0 : 1)
    } catch { fail("Unable to output simulation report.", code: 1) }
}
var scenario: MockBatteryReader.Scenario?
var watch = false
var thermalWatch = false
var diagnose = false
var hardware = false
var logEvents = false
var interval: Double?
var count: Int?
var index = 0
while index < args.count {
    let arg = args[index]
    index += 1
    switch arg {
    case "--hardware":
        guard !hardware else { fail("Duplicate --hardware") }
        hardware = true
    case "--diagnose":
        guard !diagnose else { fail("Duplicate --diagnose") }
        diagnose = true
    case "--log-events":
        guard !logEvents else { fail("Duplicate --log-events") }
        logEvents = true
    case "--thermal":
        guard !thermalWatch else { fail("Duplicate --thermal") }
        thermalWatch = true
    case "--watch":
        guard !watch else { fail("Duplicate --watch") }
        watch = true
    case "--mock":
        guard scenario == nil, index < args.count,
              let value = MockBatteryReader.Scenario(rawValue: args[index]) else { fail("Invalid --mock") }
        scenario = value
        index += 1
    case "--interval":
        guard interval == nil, index < args.count,
              let value = Double(args[index]), value.isFinite, (1...300).contains(value) else { fail("Invalid --interval") }
        interval = value
        index += 1
    case "--count":
        guard count == nil, index < args.count,
              let value = Int(args[index]), (1...100000).contains(value) else { fail("Invalid --count") }
        count = value
        index += 1
    default:
        fail("Invalid arguments. Use --help.")
    }
}
guard !thermalWatch || (watch && scenario == nil) else { fail("--thermal requires system --watch") }
guard watch || (interval == nil && count == nil && !logEvents) else { fail("--interval, --count and --log-events require --watch") }
guard !(watch && diagnose) else { fail("--diagnose cannot be combined with --watch") }
guard !hardware || (!watch && !diagnose) else { fail("--hardware cannot be combined with --watch or --diagnose") }

let reading: BatteryReading
if let scenario { reading = MockBatteryReader(scenario: scenario) }
else { reading = SystemBatteryReader() }
let encoder = JSONEncoder()
encoder.outputFormatting = watch ? [.sortedKeys] : [.prettyPrinted, .sortedKeys]
encoder.dateEncodingStrategy = .iso8601

func output<T: Encodable>(_ value: T) throws {
    let data = try encoder.encode(value)
    try FileHandle.standardOutput.write(contentsOf: data + Data("\n".utf8))
}

if !watch {
    do {
        let snapshot = reading.snapshot()
        if hardware { try output(CompatibilityMatrix.evaluate(host: HostIdentityReader.read(), snapshot: snapshot)) }
        else if diagnose { try output(DiagnosticReport(host: HostIdentityReader.read(), snapshot: snapshot)) }
        else { try output(snapshot) }
    }
    catch { fail("Unable to output battery snapshot.", code: 1) }
} else {
    guard let configuration = MonitoringConfiguration(interval: interval ?? 30) else { fail("Invalid configuration") }
    let monitor = BatteryMonitor(reader: reading, configuration: configuration, observeSystem: scenario == nil)
    let thermalCoordinator: MonitorThermalCoordinator?
    do { thermalCoordinator = thermalWatch ? try MonitorThermalCoordinator() : nil }
    catch { fail("Unable to initialize thermal monitor.", code: 1) }
    var done = false
    var result: Int32 = 0
    var emitted = 0
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    signal(SIGPIPE, SIG_IGN)
    let signals = [SIGINT, SIGTERM].map { number in
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { done = true }
        source.resume()
        return source
    }
    monitor.start { update in
        guard !done else { return }
        do {
            if let thermalCoordinator { try output(thermalCoordinator.consume(update)) }
            else { try output(update) }
            if logEvents {
                let log = try encoder.encode(MonitorLogRecord(update: update))
                try FileHandle.standardError.write(contentsOf: log + Data("\n".utf8))
            }
            emitted += 1
            if let count, emitted >= count { done = true }
        } catch {
            result = 1
            done = true
        }
    }
    while !done {
        _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 1))
    }
    monitor.stop()
    signals.forEach { $0.cancel() }
    if result != 0 { fail("Unable to output monitor update.", code: result) }
}

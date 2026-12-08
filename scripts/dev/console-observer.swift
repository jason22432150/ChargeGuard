// Development-only console diagnostic. Never an identity/authorization provider.
// No ChargeGuard modules, persistent storage, network, service or hardware access.
import Foundation
import CoreFoundation
import SystemConfiguration
import Darwin
import Dispatch

private struct Options {
    let run: UUID
    let scenario: String
    let a: uid_t
    let b: uid_t
    let seconds: Int

    static func parse(_ args: [String]) -> Options? {
        guard args.count == 6, args[0] == "--observe",
              let run = UUID(uuidString: args[1]),
              (1...10).map({ String(format: "GUI-%02d", $0) }).contains(args[2]),
              let a = uid_t(args[3]), let b = uid_t(args[4]),
              a != b, a != 0, b != 0, a != uid_t.max, b != uid_t.max,
              let seconds = Int(args[5]), (1...120).contains(seconds) else { return nil }
        return Options(run: run, scenario: args[2], a: a, b: b, seconds: seconds)
    }

    func alias(present: Bool, uid: uid_t) -> String {
        guard present, uid != 0, uid != uid_t.max else { return "unknown" }
        if uid == a { return "A" }
        if uid == b { return "B" }
        return "other"
    }
}

private struct Row: Encodable {
    let run: UUID
    let scenario: String
    let instance: UUID
    let sequence: Int
    let elapsed: Double
    let event: String
    let console: String?
    let generation: UInt64?
    let status: String
    let truncated: Bool
}

private final class Trace {
    let options: Options
    let instance = UUID()
    let start: Double
    private(set) var rows: [Row] = []
    private(set) var truncated = false
    private(set) var generation: UInt64? = 1
    private let limit = 1024
    private var last: Double = 0

    init(_ options: Options, start: Double) {
        self.options = options
        self.start = start
    }

    var hasSpace: Bool { rows.count < limit - 2 && !truncated }

    // Observe the clock even when no trace row is emitted. Once invalid,
    // never restore the generation in this instance.
    func checkClock(_ now: Double) -> Bool {
        let elapsed = now - start
        guard start.isFinite, start >= 0, now.isFinite,
              elapsed.isFinite, elapsed >= last else {
            generation = nil
            return false
        }
        last = elapsed
        return true
    }

    // The final two slots are reserved for stop and cleanup.
    @discardableResult
    func append(_ event: String, status: String = "ok", console: String? = nil,
                now: Double, terminal: Bool = false) -> Bool {
        guard rows.count < limit, terminal || hasSpace else {
            truncated = true
            generation = nil
            return false
        }
        let validTime = checkClock(now)
        rows.append(Row(run: options.run, scenario: options.scenario, instance: instance,
                        sequence: rows.count + 1, elapsed: last, event: event,
                        console: validTime ? console : nil, generation: generation,
                        status: validTime ? status : "invalidClock", truncated: truncated))
        return validTime
    }

    func invalidate() { generation = nil }

    func hint(now: Double) -> Bool {
        guard let old = generation else { return false }
        let (next, overflow) = old.addingReportingOverflow(1)
        generation = overflow ? nil : next
        guard !overflow else { return false }
        return append("hint", now: now) && append("invalidation", now: now)
    }

    func markLimit() { truncated = true; generation = nil }
}

private final class Hints {
    // Callback and reads occur on the same foreground CFRunLoop.
    var pending = false
}

private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var requested = false
    func request() { lock.lock(); requested = true; lock.unlock() }
    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested
    }
}

private func monotonicUptime() -> Double { ProcessInfo.processInfo.systemUptime }

private func observe(_ options: Options, cancellation: Cancellation) -> (Trace, Bool) {
    let trace = Trace(options, start: monotonicUptime())
    let hints = Hints()
    var context = SCDynamicStoreContext(version: 0,
        info: Unmanaged.passUnretained(hints).toOpaque(),
        retain: nil, release: nil, copyDescription: nil)
    let callback: SCDynamicStoreCallBack = { _, _, info in
        guard let info = info else { return }
        Unmanaged<Hints>.fromOpaque(info).takeUnretainedValue().pending = true
    }
    let loop = CFRunLoopGetCurrent()
    let mode = CFRunLoopMode(rawValue: "ChargeGuard.DevConsoleObserver" as CFString)
    let key = SCDynamicStoreKeyCreateConsoleUser(nil)
    var store: SCDynamicStore?
    var source: CFRunLoopSource?
    var stop = "setupFailed"
    var cleanupOK = true
    var success = false
    let deadline = trace.start + Double(options.seconds)

    func sample(_ store: SCDynamicStore) -> Bool {
        let before = monotonicUptime()
        guard trace.checkClock(before), trace.generation != nil,
              trace.hasSpace, !cancellation.cancelled, before < deadline else { return false }
        var uid = uid_t.max
        let present = SCDynamicStoreCopyConsoleUser(store, &uid, nil) != nil
        let now = monotonicUptime()
        guard trace.checkClock(now), trace.generation != nil,
              now < deadline, !cancellation.cancelled else { return false }
        let alias = options.alias(present: present, uid: uid)
        return trace.append("snapshot", status: alias == "unknown" ? "unknown" : "observed",
                            console: alias, now: now)
    }

    func run() {
        guard trace.append("start", now: monotonicUptime()) else { stop = "invalidClock"; return }
        guard !cancellation.cancelled else { stop = "cancelled"; success = true; return }
        guard let created = SCDynamicStoreCreate(nil,
            "ChargeGuard.DevConsoleObserver" as CFString, callback, &context) else { return }
        store = created
        guard SCDynamicStoreSetNotificationKeys(created, [key] as CFArray, nil),
              let made = SCDynamicStoreCreateRunLoopSource(nil, created, 0) else { return }
        source = made
        guard CFRunLoopSourceIsValid(made) else { return }
        CFRunLoopAddSource(loop, made, mode)
        guard CFRunLoopContainsSource(loop, made, mode) else { return }
        guard trace.append("subscriptionReady", now: monotonicUptime()) else { stop = "invalidClock"; return }
        guard sample(created) else { stop = "sampleInterrupted"; return }
        while true {
            if cancellation.cancelled { stop = "cancelled"; success = true; return }
            if !trace.hasSpace { trace.markLimit(); stop = "eventLimit"; return }
            let now = monotonicUptime()
            guard trace.checkClock(now) else { stop = "invalidClock"; return }
            let remaining = deadline - now
            guard remaining.isFinite else { stop = "invalidClock"; return }
            if remaining <= 0 { stop = "durationReached"; success = true; return }
            let result = CFRunLoopRunInMode(mode, min(remaining, 0.1), true)
            let afterWait = monotonicUptime()
            guard trace.checkClock(afterWait) else { stop = "invalidClock"; return }
            if result == .finished || result == .stopped {
                trace.invalidate()
                trace.append("gap", status: "runLoopEnded", now: monotonicUptime())
                stop = "runLoopEnded"
                return
            }
            // A hint already delivered at the boundary must not disappear
            // behind a normal completion marker. Do not sample past the window.
            if hints.pending && (cancellation.cancelled || afterWait >= deadline) {
                trace.invalidate()
                trace.append("gap", status: "hintAtStop", now: afterWait)
                stop = "hintAtStop"
                return
            }
            if cancellation.cancelled { stop = "cancelled"; success = true; return }
            if afterWait >= deadline { stop = "durationReached"; success = true; return }
            if hints.pending {
                hints.pending = false
                guard trace.hint(now: monotonicUptime()), sample(created) else {
                    if !trace.hasSpace { trace.markLimit(); stop = "eventLimit" }
                    else { stop = "sampleInterrupted" }
                    return
                }
            }
        }
    }
    run()

    // Always attempt all cleanup steps; do not publish a current identity.
    trace.invalidate()
    if let made = source {
        CFRunLoopRemoveSource(loop, made, mode)
        if CFRunLoopContainsSource(loop, made, mode) { cleanupOK = false }
        CFRunLoopSourceInvalidate(made)
        if CFRunLoopSourceIsValid(made) { cleanupOK = false }
    }
    if let created = store, !SCDynamicStoreSetNotificationKeys(created, [] as CFArray, nil) {
        cleanupOK = false
    }
    source = nil
    store = nil
    withExtendedLifetime(hints) {}
    let stopped = trace.append("stop", status: stop, now: monotonicUptime(), terminal: true)
    let cleaned = trace.append("cleanup", status: cleanupOK ? "ok" : "failed",
                               now: monotonicUptime(), terminal: true)
    return (trace, success && cleanupOK && stopped && cleaned && !trace.truncated)
}

private func selfTest() -> Bool {
    let args = ["--observe", "a18f7b14-01d0-4e7b-9f65-bb203fce8fe4", "GUI-01", "12345", "12346", "120"]
    guard let o = Options.parse(args),
          Options.parse(Array(args.dropLast())) == nil,
          Options.parse(Array(args.dropLast()) + ["121"]) == nil,
          Options.parse(Array(args.prefix(4)) + ["12345", "120"]) == nil,
          Options.parse(Array(args.prefix(2)) + ["bad", "12345", "12346", "120"]) == nil,
          o.alias(present: true, uid: 12345) == "A",
          o.alias(present: true, uid: 12346) == "B",
          o.alias(present: true, uid: 12347) == "other",
          o.alias(present: false, uid: 12345) == "unknown",
          o.alias(present: true, uid: 0) == "unknown",
          o.alias(present: true, uid: uid_t.max) == "unknown" else { return false }
    let trace = Trace(o, start: 10)
    guard trace.append("start", now: 10), trace.hint(now: 11),
          trace.generation == 2 else { return false }
    while trace.hasSpace {
        guard trace.append("snapshot", console: "A", now: 11) else { return false }
    }
    guard !trace.append("snapshot", console: "B", now: 11), trace.truncated,
          trace.generation == nil,
          trace.append("stop", status: "eventLimit", now: 12, terminal: true),
          trace.append("cleanup", now: 12, terminal: true),
          trace.rows.count == 1024,
          trace.rows.map(\.sequence) == Array(1...1024),
          trace.rows.last?.truncated == true else { return false }
    let badClock = Trace(o, start: 10)
    guard badClock.append("start", now: 10),
          !badClock.append("snapshot", console: "A", now: 9),
          badClock.rows.last?.console == nil, badClock.generation == nil else { return false }
    let idleClock = Trace(o, start: 10)
    guard idleClock.append("start", now: 10),
          idleClock.checkClock(12),
          !idleClock.checkClock(11), idleClock.generation == nil,
          idleClock.checkClock(13), idleClock.generation == nil,
          !idleClock.hint(now: 13) else { return false }
    for start in [Double.nan, .infinity, -1] {
        let invalid = Trace(o, start: start)
        guard !invalid.checkClock(10), invalid.generation == nil else { return false }
    }
    let invalidSample = Trace(o, start: 10)
    guard invalidSample.checkClock(11), !invalidSample.checkClock(.nan),
          invalidSample.generation == nil else { return false }
    guard let data = try? JSONEncoder().encode(trace.rows),
          let json = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
          json.count == 1024,
          json.allSatisfy({ Set($0.keys).isSubset(of: [
              "run", "scenario", "instance", "sequence", "elapsed", "event",
              "console", "generation", "status", "truncated"]) }),
          !json.contains(where: { ($0["console"] as? String).map { !["A", "B", "other", "unknown"].contains($0) } ?? false })
          else { return false }
    return true
}

// Keep private implementation types local to the entry point.
private func main() {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--self-test"] {
        if selfTest() { print("self-test ok"); exit(0) }
        print("self-test failed")
        exit(1)
    }
    guard let options = Options.parse(args), getuid() != 0, getuid() == geteuid(),
          isatty(STDIN_FILENO) == 1, tcgetpgrp(STDIN_FILENO) == getpgrp() else {
        // Never echo arguments, user paths or identifiers.
        fputs("invalid arguments or non-foreground/unprivileged context required\n", stderr)
        exit(2)
    }
    let cancellation = Cancellation()
    let queue = DispatchQueue(label: "ChargeGuard.DevConsoleObserver.cancel")
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let signals = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
        let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
        source.setEventHandler { cancellation.request() }
        source.resume()
        return source
    }
    let (trace, success) = observe(options, cancellation: cancellation)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    do {
        // Buffer only the bounded, redacted trace; no local files or network.
        // Logout/forced exit before normal completion may lose the entire trace.
        for row in trace.rows {
            let data = try encoder.encode(row)
            try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
        }
    } catch {
        fputs("trace output failed\n", stderr)
        exit(1)
    }
    withExtendedLifetime(signals) {}
    exit(success ? 0 : 1)
}

main()

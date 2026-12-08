// Development-only console diagnostic. Never an identity/authorization provider.
// No ChargeGuard modules, persistent storage, network, service or hardware access.
import Foundation
import CoreFoundation
import SystemConfiguration
import Darwin
import Dispatch

private struct Invocation {
    let run: UUID
    let scenario: String
    let seconds: Int

    static func parse(_ args: [String]) -> Invocation? {
        guard args.count == 4, args[0] == "--observe",
              let run = UUID(uuidString: args[1]),
              (1...10).map({ String(format: "GUI-%02d", $0) }).contains(args[2]),
              let seconds = Int(args[3]), (1...120).contains(seconds) else { return nil }
        return Invocation(run: run, scenario: args[2], seconds: seconds)
    }
}

private struct UIDPair {
    let a: uid_t
    let b: uid_t

    // Exactly two decimal ASCII fields, one space and a final newline.
    // Reject trailing records, signs, leading zeroes, overflow and sentinels.
    static func parse(_ bytes: [UInt8]) -> UIDPair? {
        guard bytes.count <= 22, bytes.last == 10 else { return nil }
        let fields = bytes.dropLast().split(separator: 32, omittingEmptySubsequences: false)
        guard fields.count == 2 else { return nil }
        func number(_ field: ArraySlice<UInt8>) -> uid_t? {
            guard (1...10).contains(field.count),
                  field.first != 48, field.allSatisfy({ (48...57).contains($0) }),
                  let value = uid_t(String(decoding: field, as: UTF8.self)),
                  value != 0, value != uid_t.max else { return nil }
            return value
        }
        guard let a = number(fields[0]), let b = number(fields[1]), a != b else { return nil }
        return UIDPair(a: a, b: b)
    }
}

private struct Options {
    let run: UUID
    let scenario: String
    let a: uid_t
    let b: uid_t
    let seconds: Int

    init(_ invocation: Invocation, _ pair: UIDPair) {
        run = invocation.run
        scenario = invocation.scenario
        seconds = invocation.seconds
        a = pair.a
        b = pair.b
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

// Accept a dedicated inherited anonymous pipe, not argv, env, or a path.
// Ownership of the descriptor transfers to this function. No input is echoed.
// Nonblocking reads and a short awake-time budget bound the handshake.
private func readPair(fd: Int32, cancellation: Cancellation,
                      budget: Double = 5) -> UIDPair? {
    defer { _ = Darwin.close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0,
          (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFIFO),
          budget.isFinite, budget > 0, budget <= 5 else { return nil }
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, (flags & O_ACCMODE) == O_RDONLY,
          fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }

    func receive() -> UIDPair? {
        let start = monotonicUptime()
        var last = start
        var bytes: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 23)
        while !cancellation.cancelled {
            let now = monotonicUptime()
            guard now.isFinite, now >= last, now - start < budget else { return nil }
            last = now
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&item, 1, 50)
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if ready == 0 { continue }
            guard (item.revents & Int16(POLLERR | POLLNVAL)) == 0 else { return nil }
            let count = chunk.withUnsafeMutableBytes {
                Darwin.read(fd, $0.baseAddress, $0.count)
            }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return nil
            }
            let afterRead = monotonicUptime()
            guard !cancellation.cancelled, afterRead.isFinite, afterRead >= last,
                  afterRead - start < budget else { return nil }
            last = afterRead
            if count == 0 { return UIDPair.parse(bytes) }
            guard bytes.count + count <= 22 else { return nil }
            bytes.append(contentsOf: chunk.prefix(count))
        }
        return nil
    }
    let pair = receive()
    // Restore inherited open-file-description flags before closing our fd.
    guard fcntl(fd, F_SETFL, flags) == 0 else { return nil }
    return pair
}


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
    let args = ["--observe", "a18f7b14-01d0-4e7b-9f65-bb203fce8fe4", "GUI-01", "120"]
    guard let invocation = Invocation.parse(args),
          let pair = UIDPair.parse(Array("12345 12346\n".utf8)),
          Invocation.parse(Array(args.dropLast())) == nil,
          Invocation.parse(Array(args.dropLast()) + ["121"]) == nil,
          Invocation.parse(Array(args.dropLast()) + ["12345", "12346", "120"]) == nil,
          Invocation.parse(Array(args.prefix(2)) + ["bad", "120"]) == nil else { return false }
    for invalid in ["", "12345 12346", "12345 12345\n", "0 1\n",
                    "4294967295 1\n", "4294967296 1\n", "01 2\n",
                    "+1 2\n", "1  2\n", "1 2\n3 4\n", "1\t2\n"] {
        guard UIDPair.parse(Array(invalid.utf8)) == nil else { return false }
    }
    let o = Options(invocation, pair)
    guard o.alias(present: true, uid: 12345) == "A",
          o.alias(present: true, uid: 12346) == "B",
          o.alias(present: true, uid: 12347) == "other",
          o.alias(present: false, uid: 12345) == "unknown",
          o.alias(present: true, uid: 0) == "unknown",
          o.alias(present: true, uid: uid_t.max) == "unknown" else { return false }
    // Exercise the actual inherited-descriptor reader with synthetic bytes.
    // The fixture transfers a duplicate read endpoint, then closes the writer.
    func pipeFixture(_ text: String, cancelled: Bool = false) -> UIDPair? {
        let pipe = Pipe()
        let fd = dup(pipe.fileHandleForReading.fileDescriptor)
        guard fd >= 0 else { return nil }
        pipe.fileHandleForReading.closeFile()
        pipe.fileHandleForWriting.write(Data(text.utf8))
        pipe.fileHandleForWriting.closeFile()
        let token = Cancellation()
        if cancelled { token.request() }
        return readPair(fd: fd, cancellation: token)
    }
    guard let fromPipe = pipeFixture("12345 12346\n"),
          fromPipe.a == 12345, fromPipe.b == 12346,
          pipeFixture("1 2\n3 4\n") == nil,
          pipeFixture(String(repeating: "9", count: 23)) == nil,
          pipeFixture("1 2\n", cancelled: true) == nil else { return false }
    let stalled = Pipe()
    let stalledFD = dup(stalled.fileHandleForReading.fileDescriptor)
    guard stalledFD >= 0 else { return false }
    let timedOut = readPair(fd: stalledFD, cancellation: Cancellation(), budget: 0.05)
    stalled.fileHandleForReading.closeFile()
    stalled.fileHandleForWriting.closeFile()
    guard timedOut == nil else { return false }
    let nullFD = open("/dev/null", O_RDONLY)
    guard nullFD >= 0, readPair(fd: nullFD, cancellation: Cancellation()) == nil else { return false }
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

private func emitTrace(_ trace: Trace) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    for row in trace.rows {
        let data = try encoder.encode(row)
        try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
    }
}

// Deterministic wire-format fixture; no system/session observation.
private func traceSelfTest() -> Bool {
    guard let invocation = Invocation.parse(["--observe",
        "a18f7b14-01d0-4e7b-9f65-bb203fce8fe4", "GUI-01", "1"]),
        let pair = UIDPair.parse(Array("12345 12346\n".utf8)) else { return false }
    let trace = Trace(Options(invocation, pair), start: 10)
    guard trace.append("start", now: 10),
          trace.append("subscriptionReady", now: 10.01),
          trace.append("snapshot", status: "observed", console: "A", now: 10.1),
          trace.hint(now: 10.2),
          trace.append("snapshot", status: "observed", console: "B", now: 10.3)
          else { return false }
    trace.invalidate()
    guard trace.append("stop", status: "durationReached", now: 11, terminal: true),
          trace.append("cleanup", now: 11.1, terminal: true) else { return false }
    do { try emitTrace(trace); return true }
    catch { return false }
}

// Keep private implementation types local to the entry point.
private func main() {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--self-test"] {
        if selfTest() { print("self-test ok"); exit(0) }
        print("self-test failed")
        exit(1)
    }
    if args == ["--trace-self-test"] {
        guard getuid() != 0, getuid() == geteuid() else { exit(2) }
        exit(traceSelfTest() ? 0 : 1)
    }
    // Offline IPC fixture: no observation, only fixed synthetic mapping.
    // No UID or input payload is returned even on failure.
    if args == ["--mapping-self-test"] {
        guard getuid() != 0, getuid() == geteuid(),
              let pair = readPair(fd: 3, cancellation: Cancellation()),
              pair.a == 12345, pair.b == 12346 else {
            fputs("mapping fixture rejected\n", stderr)
            exit(2)
        }
        print("mapping fixture ok")
        exit(0)
    }
    guard let invocation = Invocation.parse(args), getuid() != 0, getuid() == geteuid(),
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
    // The launcher must supply a dedicated read-only pipe on fd 3.
    // The old UID argv format is deliberately no longer supported.
    guard let pair = readPair(fd: 3, cancellation: cancellation),
          !cancellation.cancelled else {
        fputs("private mapping unavailable\n", stderr)
        exit(2)
    }
    let options = Options(invocation, pair)
    let (trace, success) = observe(options, cancellation: cancellation)
    // After native cleanup, allow ordinary SIGINT/SIGTERM termination even
    // if stdout blocks. A partial trace or signal exit is inconclusive.
    signals.forEach { $0.cancel() }
    signal(SIGINT, SIG_DFL)
    signal(SIGTERM, SIG_DFL)
    do {
        // Buffer only the bounded, redacted trace; no local files or network.
        // Logout/forced exit before normal completion may lose the entire trace.
        try emitTrace(trace)
    } catch {
        fputs("trace output failed\n", stderr)
        exit(1)
    }
    withExtendedLifetime(signals) {}
    exit(success ? 0 : 1)
}

main()

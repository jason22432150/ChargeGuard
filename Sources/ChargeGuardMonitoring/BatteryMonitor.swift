import Foundation
import ChargeGuardCore
#if os(macOS)
import IOKit.ps
import AppKit
import CoreFoundation
#endif

// Main-thread confined: all public calls, callbacks, and run loop sources
// must execute on the main thread. Owners must stop before releasing.
public final class BatteryMonitor {
    private let reader: BatteryReading
    private let configuration: MonitoringConfiguration
    private let observeSystem: Bool
    private var state = MonitorState()
    private var reconciliation: Timer?
    private var pending: Timer?
    private var handler: ((MonitorUpdate) -> Void)?
    public private(set) var isRunning = false
    #if os(macOS)
    private var powerSource: CFRunLoopSource?
    private var workspaceObservers: [NSObjectProtocol] = []
    #endif

    public init(reader: BatteryReading, configuration: MonitoringConfiguration,
                observeSystem: Bool = true) {
        self.reader = reader
        self.configuration = configuration
        self.observeSystem = observeSystem
    }

    public var freshness: Freshness {
        precondition(Thread.isMainThread)
        return state.freshness(at: ProcessInfo.processInfo.systemUptime, maxAge: configuration.maxAge)
    }

    @discardableResult
    public func start(_ handler: @escaping (MonitorUpdate) -> Void) -> Bool {
        precondition(Thread.isMainThread)
        guard !isRunning else { return false }
        self.handler = handler
        isRunning = true
        #if os(macOS)
        if observeSystem {
            let context = Unmanaged.passUnretained(self).toOpaque()
            if let source = IOPSNotificationCreateRunLoopSource({ context in
                guard let context else { return }
                Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue().powerChanged()
            }, context)?.takeRetainedValue() {
                powerSource = source
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            }
            let center = NSWorkspace.shared.notificationCenter
            workspaceObservers = [
                center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.prepareForSleep()
                },
                center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.resumeFromSleep()
                }
            ]
        }
        #endif
        let timer = Timer(timeInterval: configuration.interval, repeats: true) { [weak self] _ in
            self?.refresh(.reconciliation)
        }
        timer.tolerance = min(configuration.interval * 0.1, 1)
        reconciliation = timer
        RunLoop.main.add(timer, forMode: .common)
        refresh(.startup)
        return true
    }

    public func stop() {
        precondition(Thread.isMainThread)
        isRunning = false
        pending?.invalidate()
        pending = nil
        reconciliation?.invalidate()
        reconciliation = nil
        #if os(macOS)
        if let source = powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            powerSource = nil
        }
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        #endif
        handler = nil
        state.reset()
    }

    // Fixed coalescing window (not trailing debounce): sustained events cannot
    // postpone sampling forever. Reconciliation or wake cancels queued work.
    public func powerChanged() {
        precondition(Thread.isMainThread)
        guard isRunning, !state.sleeping, pending == nil else { return }
        let timer = Timer(timeInterval: configuration.debounce, repeats: false) { [weak self] _ in
            self?.refresh(.powerEvent)
        }
        pending = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    public func prepareForSleep() {
        precondition(Thread.isMainThread)
        guard isRunning, !state.sleeping else { return }
        pending?.invalidate()
        pending = nil
        state.sleep()
        emit(.sleep)
    }

    public func resumeFromSleep() {
        precondition(Thread.isMainThread)
        guard isRunning else { return }
        state.wake()
        refresh(.wake)
    }

    private func refresh(_ reason: MonitorReason) {
        precondition(Thread.isMainThread)
        guard isRunning, !state.sleeping else { return }
        pending?.invalidate()
        pending = nil
        // Measure from the start of acquisition, not after a slow read.
        let started = ProcessInfo.processInfo.systemUptime
        let snapshot = reader.snapshot()
        state.record(snapshot, at: started)
        emit(reason)
    }

    private func emit(_ reason: MonitorReason) {
        let status = freshness
        handler?(MonitorUpdate(reason: reason, freshness: status,
                               snapshot: status == .fresh ? state.snapshot : nil))
    }

    deinit {
        // The unretained IOPS callback requires deterministic teardown.
        precondition(!isRunning, "Stop BatteryMonitor on the main thread before releasing it")
    }
}

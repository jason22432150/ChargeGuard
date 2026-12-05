#if os(macOS)
import Foundation
import Combine
import ChargeGuardCore

// Internal test seam. All methods and callbacks are main-thread confined.
internal protocol PresentationMonitor: AnyObject {
    func start(_ handler: @escaping (MonitorUpdate) -> Void) -> Bool
    func stop()
}
extension BatteryMonitor: PresentationMonitor {}

public enum PresentationLifecycle: String, Sendable {
    case idle, running, stopped, failed
}

// Owned by the app delegate, not by the transient popover. A single monitor
// remains active while the panel is closed. No hardware executor or policy.
public final class BatteryPresentationModel: ObservableObject {
    @Published public private(set) var presentation: ReadOnlyPresentation?
    @Published public private(set) var lifecycle: PresentationLifecycle = .idle

    private let monitor: any PresentationMonitor
    private let clock: () -> TimeInterval
    private var session: ReadOnlyPresentationSession?
    private var token = UUID()
    private var expiryTimer: Timer?
    // Monotonic deadline of the next display invalidation, for diagnostics/tests.
    internal private(set) var expiryDeadline: TimeInterval?

    public convenience init() {
        let config = MonitoringConfiguration()!
        self.init(monitor: BatteryMonitor(reader: SystemBatteryReader(), configuration: config),
                  clock: { ProcessInfo.processInfo.systemUptime })
    }

    internal init(monitor: any PresentationMonitor, clock: @escaping () -> TimeInterval) {
        self.monitor = monitor
        self.clock = clock
    }

    @discardableResult
    public func start() -> Bool {
        precondition(Thread.isMainThread)
        guard lifecycle != .running else { return false }
        do {
            let newSession = try ReadOnlyPresentationSession()
            session = newSession
            token = UUID()
            let current = token
            lifecycle = .running
            publish(newSession.presentation(now: clock()))
            guard lifecycle == .running else { return false }
            let started = monitor.start { [weak self] update in
                guard let self, self.token == current, self.lifecycle == .running,
                      let session = self.session else { return }
                // Consume synchronously at emission. Never dispatch this to a
                // later task and accidentally regress the presentation clock.
                self.publish(session.consume(update))
            }
            if !started, lifecycle == .running { fail() }
            return started && lifecycle == .running
        } catch {
            fail()
            return false
        }
    }

    public func refresh() {
        precondition(Thread.isMainThread)
        guard lifecycle == .running, let session else { return }
        publish(session.presentation(now: clock()))
    }

    private func cancelExpiry() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        expiryDeadline = nil
    }

    private func publish(_ value: ReadOnlyPresentation) {
        cancelExpiry()
        presentation = value
        if value.phase == .fault {
            fail()
            return
        }
        guard lifecycle == .running, value.phase == .observed || value.phase == .noBattery else { return }

        // Re-evaluate only at the nearest data expiry, without reading IOKit.
        // Compute from the same uptime clock used by the presentation session.
        let now = clock()
        var remaining: [TimeInterval] = []
        if let age = value.batteryObservedAge {
            remaining.append(ReadOnlyPresentationSession.maximumBatteryAge - age)
        }
        if let age = value.temperatureObservedAge {
            remaining.append(ThermalSamplingSession.maximumAge - age)
        }
        guard let delay = remaining.min(), delay.isFinite, delay > 0, now.isFinite else { return }
        expiryDeadline = now + delay
        let current = token
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] timer in
            guard let self, self.token == current, self.expiryTimer === timer else { return }
            self.refresh()
        }
        expiryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func fail() {
        token = UUID()
        cancelExpiry()
        lifecycle = .failed
        monitor.stop()
        session = nil
        if presentation?.phase != .fault { presentation = nil }
    }

    public func stop() {
        precondition(Thread.isMainThread)
        token = UUID()
        cancelExpiry()
        if lifecycle == .running { monitor.stop() }
        presentation = session?.stop()
        session = nil
        lifecycle = .stopped
    }

    deinit {
        expiryTimer?.invalidate()
        if lifecycle == .running {
            precondition(Thread.isMainThread)
            monitor.stop()
        }
    }
}
#endif

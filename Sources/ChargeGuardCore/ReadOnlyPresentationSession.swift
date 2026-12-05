import Foundation

public enum PresentationPhase: String, Encodable, Sendable {
    case waiting, observed, noBattery, unavailable, stale, sleeping, fault, stopped
}

// Only bounded, explicitly labeled observations for a future read-only UI.
// Never exposes a mock intent, hardware command or authorization token.
public struct ReadOnlyPresentation: Encodable, Sendable {
    public let schemaVersion = 1
    public let phase: PresentationPhase
    public let source: ReadingSource?
    public let presence: BatteryPresence?
    public let chargePercent: Double?
    public let powerSource: PowerSource?
    public let isCharging: Bool?
    public let minutesToEmpty: Int?
    public let minutesToFull: Int?
    public let systemHealth: SystemBatteryHealth?
    public let diagnosticDetails: BatteryDetailPresentation?
    public let temperatureCandidateCelsius: Double?
    public let temperatureObservedAge: TimeInterval?
    public let batteryObservedAge: TimeInterval?
    public let temperaturePhysicallyVerified = false
    public let physicalControlAvailable = false
    public let notificationDeliveryAvailable = false
    public let nativeLEDControlAvailable = false
    public let executionAuthorized = false
}

// One serial in-process monitor stream, fresh instance per start.
// consume synchronously at emission; presentation uses the same uptime clock.
// No timers, persistence, background monitoring, or real control here.
public final class ReadOnlyPresentationSession {
    public static let maximumBatteryAge: TimeInterval = 60
    private let coordinator: MonitorThermalCoordinator
    private var latest: MonitorThermalReport?
    private var lastNow: TimeInterval?
    private var fault = false
    private var stopped = false

    public init() throws { coordinator = try MonitorThermalCoordinator() }

    private func advance(_ now: TimeInterval) -> Bool {
        guard !stopped, !fault else { return false }
        guard now.isFinite, now >= 0, lastNow.map({ now >= $0 }) ?? true else {
            fault = true
            latest = nil
            return false
        }
        lastNow = now
        return true
    }
    public func consume(_ update: MonitorUpdate) -> ReadOnlyPresentation {
        guard !stopped, !fault else { return empty(stopped ? .stopped : .fault) }
        guard let stamp = update.stamp, advance(stamp.emittedAt),
              update.snapshot.map({ $0.source == .ioPowerSources }) ?? true else {
            fault = true
            latest = nil
            return empty(.fault)
        }
        do {
            latest = try coordinator.consume(update)
            return presentation(now: stamp.emittedAt)
        } catch {
            fault = true
            latest = nil
            return empty(.fault)
        }
    }
    public func stop() -> ReadOnlyPresentation {
        stopped = true
        latest = nil
        return empty(.stopped)
    }
    private func empty(_ phase: PresentationPhase) -> ReadOnlyPresentation {
        .init(phase: phase, source: nil, presence: nil, chargePercent: nil,
              powerSource: nil, isCharging: nil, minutesToEmpty: nil, minutesToFull: nil, systemHealth: nil, diagnosticDetails: nil, temperatureCandidateCelsius: nil,
              temperatureObservedAge: nil, batteryObservedAge: nil)
    }
    public func presentation(now: TimeInterval) -> ReadOnlyPresentation {
        guard advance(now) else { return empty(stopped ? .stopped : .fault) }
        guard let latest else { return empty(.waiting) }
        if latest.battery.reason == .sleep { return empty(.sleeping) }
        guard latest.battery.freshness == .fresh, let snapshot = latest.battery.snapshot,
              let start = latest.battery.stamp?.acquiredAt else { return empty(.unavailable) }
        let age = now - start
        guard age.isFinite, age >= 0, age < Self.maximumBatteryAge else { return empty(.stale) }
        if snapshot.presence == .absent {
            return .init(phase: .noBattery, source: snapshot.source, presence: .absent,
                         chargePercent: nil, powerSource: nil, isCharging: nil, minutesToEmpty: nil, minutesToFull: nil, systemHealth: nil, diagnosticDetails: nil,
                         temperatureCandidateCelsius: nil, temperatureObservedAge: nil, batteryObservedAge: age)
        }
        guard snapshot.presence == .present else { return empty(.unavailable) }
        var temperature: Double?
        var thermalAge: TimeInterval?
        if latest.thermal.mode == .registryDiagnostic, latest.thermal.state == .fresh,
           let evidence = latest.thermal.evidence, evidence.status == .diagnosticOnly,
           let start = latest.thermal.windowStartedAt, now >= start,
           now - start < ThermalSamplingSession.maximumAge {
            temperature = evidence.candidateCelsius
            if temperature != nil { thermalAge = now - start }
        }
        // Contradictory power/charging flags are not shown as valid state.
        let consistent = !(snapshot.powerSource == .battery && snapshot.isCharging == true)
        return .init(phase: .observed, source: snapshot.source, presence: .present,
                     chargePercent: snapshot.chargePercent,
                     powerSource: consistent && snapshot.powerSource != .unknown ? snapshot.powerSource : nil,
                     isCharging: consistent && snapshot.powerSource != .unknown ? snapshot.isCharging : nil,
                     minutesToEmpty: consistent && snapshot.powerSource == .battery && snapshot.isCharging == false
                         ? snapshot.minutesToEmpty : nil,
                     minutesToFull: consistent && snapshot.powerSource == .adapter && snapshot.isCharging == true
                         ? snapshot.minutesToFull : nil,
                     systemHealth: snapshot.systemHealth,
                     diagnosticDetails: BatteryDetailPresentation.observe(snapshot),
                     temperatureCandidateCelsius: temperature, temperatureObservedAge: thermalAge,
                     batteryObservedAge: age)
    }
}

import Foundation

public enum NotificationPriority: String, Encodable, Sendable {
    case critical, warning, information
}

// Ordered by priority, then fixed kind order. No arbitrary message content.
public enum NotificationEvent: String, CaseIterable, Hashable, Encodable, Sendable {
    case controlReviewRequired, criticalBattery, helperUnavailable
    case chargingOverheat, dischargingOverheat, overheat, temperatureUnavailable, lowBattery
    case cooldownVerified

    public var priority: NotificationPriority {
        switch self {
        case .controlReviewRequired, .criticalBattery: return .critical
        case .cooldownVerified: return .information
        default: return .warning
        }
    }
    fileprivate var thermalReminder: Bool {
        switch self {
        case .chargingOverheat, .dischargingOverheat, .overheat, .temperatureUnavailable, .cooldownVerified: return true
        default: return false
        }
    }
    fileprivate var interval: TimeInterval { priority == .information ? 600 : 300 }
}
public struct NotificationPreferences: Equatable, Sendable {
    public let enabled: Bool
    public let thermalReminders: Bool
    public let batteryReminders: Bool
    public init(enabled: Bool = false, thermalReminders: Bool = true, batteryReminders: Bool = true) {
        self.enabled = enabled
        self.thermalReminders = thermalReminders
        self.batteryReminders = batteryReminders
    }
}
public enum NotificationDisposition: String, Encodable, Sendable {
    case preview, disabled, categoryDisabled, mutedToday, duplicate, rateLimited, invalidClock
}
public struct NotificationDecision: Encodable, Sendable {
    public let event: NotificationEvent
    public let priority: NotificationPriority
    public let disposition: NotificationDisposition
}
public struct NotificationReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let activeEvents: [NotificationEvent]
    public let decisions: [NotificationDecision]
    public let thermalMuteUntil: Date?
    public let clockFault: Bool
    public let simulated = true
    public let deliveryAuthorized = false
    public let executionAuthorized = false
}
public enum NotificationClockError: Error, Equatable, Sendable { case invalidClock, simulationRequired }

// Mapping only; no policy mutations. The result is a simulated signal, not
// a claim of real hardware state or successful delivery.
public enum NotificationSignals {
    public static func policy(_ decision: PolicyDecision) -> Set<NotificationEvent> {
        var events = Set<NotificationEvent>()
        switch decision.lowBattery.level {
        case .critical: events.insert(.criticalBattery)
        case .low: events.insert(.lowBattery)
        default: break
        }
        switch decision.thermal.warning {
        case .chargingOverheat?: events.insert(.chargingOverheat)
        case .dischargingOverheat?: events.insert(.dischargingOverheat)
        case .overheat?: events.insert(.overheat)
        case .temperatureUnavailable?: events.insert(.temperatureUnavailable)
        case nil: break
        }
        return events
    }
}

// In-memory preview coordinator, serialized caller. Bounded by finite event
// kinds, no queue/timer/network, no persisted settings, no native delivery.
// One event per kind per interval; global noncritical gap is 30 seconds.
// Critical events have independent per-kind limits, never bypass their own.
public final class NotificationCoordinator {
    public static let noncriticalGap: TimeInterval = 30
    private let calendar: Calendar
    private var lastNow: TimeInterval?
    private var lastWall: Date?
    private var lastPreview: [NotificationEvent: TimeInterval] = [:]
    private var lastNoncritical: TimeInterval?
    private var muteUntil: Date?
    private var fault = false

    public init(timeZone: TimeZone = .current, simulationAllowed: Bool = false) throws {
        guard simulationAllowed else { throw NotificationClockError.simulationRequired }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        calendar = cal
    }
    private func advance(now: TimeInterval, wall: Date) -> Bool {
        guard !fault, now.isFinite, now >= 0,
              wall.timeIntervalSince1970.isFinite,
              (-2_208_988_800...7_258_118_400).contains(wall.timeIntervalSince1970),
              lastNow.map({ now >= $0 }) ?? true,
              lastWall.map({ wall >= $0 }) ?? true else {
            fault = true
            return false
        }
        lastNow = now
        lastWall = wall
        if let muteUntil, wall >= muteUntil { self.muteUntil = nil }
        return true
    }

    // A fixed session time zone avoids midnight moving when the OS zone changes.
    // Calendar day boundaries (including DST) are not assumed to be 24 hours.
    public func muteThermalToday(now: TimeInterval, wall: Date) throws {
        guard advance(now: now, wall: wall),
              let end = calendar.dateInterval(of: .day, for: wall)?.end, end > wall else {
            fault = true
            throw NotificationClockError.invalidClock
        }
        muteUntil = end
    }

    public func evaluate(_ events: Set<NotificationEvent>, preferences: NotificationPreferences,
                         now: TimeInterval, wall: Date) -> NotificationReport {
        // Critical battery replaces the less severe low battery signal.
        var normalized = events
        if normalized.contains(.criticalBattery) { normalized.remove(.lowBattery) }
        let ordered = NotificationEvent.allCases.filter { normalized.contains($0) }
        let valid = advance(now: now, wall: wall)
        var decisions: [NotificationDecision] = []
        for event in ordered {
            let disposition: NotificationDisposition
            if !valid { disposition = .invalidClock }
            else if !preferences.enabled { disposition = .disabled }
            else if event.thermalReminder && !preferences.thermalReminders { disposition = .categoryDisabled }
            else if event == .lowBattery && !preferences.batteryReminders { disposition = .categoryDisabled }
            else if event.thermalReminder && muteUntil != nil { disposition = .mutedToday }
            else if let previous = lastPreview[event], now - previous < event.interval { disposition = .duplicate }
            else if event.priority != .critical,
                    let previous = lastNoncritical, now - previous < Self.noncriticalGap { disposition = .rateLimited }
            else {
                disposition = .preview
                lastPreview[event] = now
                if event.priority != .critical { lastNoncritical = now }
            }
            decisions.append(.init(event: event, priority: event.priority, disposition: disposition))
        }
        return .init(activeEvents: ordered, decisions: decisions, thermalMuteUntil: muteUntil, clockFault: fault)
    }
}

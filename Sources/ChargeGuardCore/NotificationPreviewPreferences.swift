import Foundation

// Independent UI-only preferences. Enabled means preview, not native delivery.
public struct NotificationPreviewPreferences: Codable, Equatable, Sendable {
    public var enabled = false
    public var thermalReminders = true
    public var batteryReminders = true
    public init() {}
    public var coordinatorPreferences: NotificationPreferences {
        .init(enabled: enabled, thermalReminders: thermalReminders, batteryReminders: batteryReminders)
    }
}
public enum NotificationPreviewLoadState: Equatable, Sendable { case defaults, loaded, needsReset }
public struct NotificationPreviewLoadResult: Equatable, Sendable {
    public let preferences: NotificationPreviewPreferences
    public let state: NotificationPreviewLoadState
}
public enum NotificationPreviewError: Error, Equatable, Sendable {
    case needsReset, invalidEncoding, invalidAdvance
}
public final class NotificationPreviewStore {
    public static let key = "ChargeGuard.notificationPreview.v1"
    public static let maximumBytes = 4096
    private struct Record: Codable {
        let schemaVersion: Int
        let preferences: NotificationPreviewPreferences
    }
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private func encode(_ p: NotificationPreviewPreferences) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Record(schemaVersion: 1, preferences: p))
        guard data.count <= Self.maximumBytes else { throw NotificationPreviewError.invalidEncoding }
        return data
    }
    public func load() -> NotificationPreviewLoadResult {
        guard let raw = defaults.object(forKey: Self.key) else {
            return .init(preferences: .init(), state: .defaults)
        }
        guard let data = raw as? Data, data.count <= Self.maximumBytes,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.schemaVersion == 1,
              let canonical = try? encode(record.preferences), canonical == data else {
            return .init(preferences: .init(), state: .needsReset)
        }
        return .init(preferences: record.preferences, state: .loaded)
    }
    public func save(_ value: NotificationPreviewPreferences) throws {
        guard load().state != .needsReset else { throw NotificationPreviewError.needsReset }
        defaults.set(try encode(value), forKey: Self.key)
    }
    @discardableResult
    public func reset() throws -> NotificationPreviewPreferences {
        let value = NotificationPreviewPreferences()
        defaults.set(try encode(value), forKey: Self.key)
        return value
    }
}

// Explicit deterministic UTC test timeline; no clock from the real machine,
// no sensor subscription, and no saved mute/queue/notification side effects.
public final class NotificationPreviewSession {
    public static let initialWall = Date(timeIntervalSince1970: 1_735_775_990)
    public static let maximumElapsed = 7 * 86400
    private let coordinator: NotificationCoordinator
    public private(set) var elapsed = 0
    public var wall: Date { Self.initialWall.addingTimeInterval(Double(elapsed)) }
    public init(simulationAllowed: Bool = false) throws {
        guard simulationAllowed else { throw NotificationClockError.simulationRequired }
        coordinator = try NotificationCoordinator(timeZone: TimeZone(secondsFromGMT: 0)!, simulationAllowed: true)
    }
    public func evaluate(_ events: Set<NotificationEvent>, preferences: NotificationPreviewPreferences) -> NotificationReport {
        coordinator.evaluate(events, preferences: preferences.coordinatorPreferences, now: Double(elapsed), wall: wall)
    }
    public func muteThermalToday(preferences: NotificationPreviewPreferences) throws -> NotificationReport {
        try coordinator.muteThermalToday(now: Double(elapsed), wall: wall)
        return evaluate([], preferences: preferences)
    }
    public func advance(seconds: Int, preferences: NotificationPreviewPreferences) throws -> NotificationReport {
        guard (1...86400).contains(seconds), seconds <= Self.maximumElapsed - elapsed
            else { throw NotificationPreviewError.invalidAdvance }
        elapsed += seconds
        return evaluate([], preferences: preferences)
    }
    public func nextDay(preferences: NotificationPreviewPreferences) throws -> NotificationReport {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let end = calendar.dateInterval(of: .day, for: wall)?.end else {
            throw NotificationPreviewError.invalidAdvance
        }
        return try advance(seconds: Int(end.timeIntervalSince(wall)), preferences: preferences)
    }
}

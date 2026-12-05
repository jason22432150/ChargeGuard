import Foundation

public enum MonitorReason: String, Encodable, Sendable {
    case startup, powerEvent, reconciliation, sleep, wake
}

public enum Freshness: String, Encodable, Sendable {
    case fresh, stale, unavailable
}

// This tracks acquisition age, not sensor-level validity. Diagnostic registry
// values remain unverified even when the acquisition is recent.
public struct MonitorState: Sendable {
    public private(set) var snapshot: BatterySnapshot?
    private var acquiredAt: TimeInterval?
    public private(set) var sleeping = false

    public init() {}

    public mutating func record(_ value: BatterySnapshot, at uptime: TimeInterval) {
        guard !sleeping, uptime.isFinite, uptime >= 0 else { return }
        snapshot = value
        acquiredAt = uptime
    }

    public mutating func sleep() {
        sleeping = true
        acquiredAt = nil
    }

    public mutating func wake() {
        sleeping = false
        acquiredAt = nil
    }

    public mutating func reset() {
        self = MonitorState()
    }

    public func freshness(at uptime: TimeInterval, maxAge: TimeInterval) -> Freshness {
        guard snapshot != nil else { return .unavailable }
        guard !sleeping, let acquiredAt, uptime.isFinite, maxAge.isFinite,
              maxAge > 0, uptime >= acquiredAt, uptime - acquiredAt < maxAge else { return .stale }
        return .fresh
    }
}

// Process-local observation envelope, not a machine identity or sensor clock.
public struct MonitorObservationStamp: Encodable, Sendable {
    public let sessionID: UUID
    public let generation: Int
    public let sequence: Int
    public let acquiredAt: TimeInterval?
    public let emittedAt: TimeInterval

    public init(sessionID: UUID, generation: Int, sequence: Int,
                acquiredAt: TimeInterval?, emittedAt: TimeInterval) {
        self.sessionID = sessionID
        self.generation = generation
        self.sequence = sequence
        self.acquiredAt = acquiredAt
        self.emittedAt = emittedAt
    }
}

public struct MonitorUpdate: Encodable, Sendable {
    public let reason: MonitorReason
    public let freshness: Freshness
    public let snapshot: BatterySnapshot?
    public let stamp: MonitorObservationStamp?
    public init(reason: MonitorReason, freshness: Freshness, snapshot: BatterySnapshot?,
                stamp: MonitorObservationStamp? = nil) {
        self.reason = reason
        self.freshness = freshness
        self.snapshot = snapshot
        self.stamp = stamp
    }
}

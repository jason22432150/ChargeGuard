import Foundation

// This engine accepts simulated snapshots only for active policy preview.
// Observed hardware, including IOKit data, cannot enable this path in P02.
public enum PolicyState: String, Encodable, Sendable {
    case systemManaged, monitorOnly, blocked, readyForEvaluation
}

public enum PolicyReason: String, Encodable, Sendable {
    case disabled, noSnapshot, staleSnapshot, unsupportedSource, hardwareControlUnavailable
    case noInternalBattery, batteryPresenceUnknown, invalidChargePercent, unknownPowerSource
    case unknownChargingState, onBattery, inconsistentPowerState, sleeping, simulationReady
}

public enum PolicyIntent: String, Encodable, Sendable {
    case none
}

public struct PolicyInput: Sendable {
    public let settings: PolicySettings
    public let freshness: Freshness
    public let snapshot: BatterySnapshot?
    public let sleeping: Bool

    public init(settings: PolicySettings, freshness: Freshness,
                snapshot: BatterySnapshot?, sleeping: Bool = false) {
        self.settings = settings
        self.freshness = freshness
        self.snapshot = snapshot
        self.sleeping = sleeping
    }
}

public struct PolicyDecision: Encodable, Equatable, Sendable {
    public let state: PolicyState
    public let reason: PolicyReason
    public let intent: PolicyIntent
    public let executionAuthorized: Bool

    fileprivate init(state: PolicyState, reason: PolicyReason) {
        self.state = state
        self.reason = reason
        intent = .none
        executionAuthorized = false
    }
}

public enum PolicyEngine {
    // Pure function: no clock, file system, IOKit, mutable singleton, or writes.
    // P02-001 is a preflight gate. No threshold decisions are implemented yet.
    public static func evaluate(_ input: PolicyInput) -> PolicyDecision {
        func decision(_ state: PolicyState, _ reason: PolicyReason) -> PolicyDecision {
            .init(state: state, reason: reason)
        }

        guard input.settings.enabled else { return decision(.systemManaged, .disabled) }
        guard !input.sleeping else { return decision(.blocked, .sleeping) }
        guard let snapshot = input.snapshot, input.freshness != .unavailable else {
            return decision(.blocked, .noSnapshot)
        }
        guard input.freshness == .fresh else { return decision(.blocked, .staleSnapshot) }
        guard snapshot.source != .unsupported else { return decision(.blocked, .unsupportedSource) }
        guard snapshot.presence != .absent else { return decision(.blocked, .noInternalBattery) }
        guard snapshot.presence == .present else { return decision(.blocked, .batteryPresenceUnknown) }
        guard let soc = snapshot.chargePercent, soc.isFinite, (0...100).contains(soc) else {
            return decision(.blocked, .invalidChargePercent)
        }
        guard snapshot.powerSource != .unknown else { return decision(.blocked, .unknownPowerSource) }
        guard let charging = snapshot.isCharging else { return decision(.blocked, .unknownChargingState) }
        if snapshot.powerSource == .battery {
            return charging ? decision(.blocked, .inconsistentPowerState) : decision(.monitorOnly, .onBattery)
        }
        guard snapshot.source == .mock else { return decision(.monitorOnly, .hardwareControlUnavailable) }
        return decision(.readyForEvaluation, .simulationReady)
    }
}

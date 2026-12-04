import Foundation

// This engine accepts simulated snapshots only for active policy preview.
// Observed hardware, including IOKit data, cannot enable this path in P02.
public enum PolicyState: String, Encodable, Sendable {
    case systemManaged, monitorOnly, blocked, readyForEvaluation, chargingAllowed, holding
}

public enum PolicyReason: String, Encodable, Sendable {
    case disabled, noSnapshot, staleSnapshot, unsupportedSource, hardwareControlUnavailable
    case noInternalBattery, batteryPresenceUnknown, invalidChargePercent, unknownPowerSource
    case unknownChargingState, onBattery, inconsistentPowerState, sleeping, simulationReady
    case atOrBelowLowerLimit, atOrAboveUpperLimit, latchedCharging, latchedHolding
    case initialObservedCharging, initialObservedHolding
}

public enum PolicyIntent: String, Encodable, Sendable {
    case none, allowCharging, inhibitCharging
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
    public let nextMemory: PolicyMemory

    fileprivate init(state: PolicyState, reason: PolicyReason,
                     intent: PolicyIntent = .none, nextMemory: PolicyMemory = .init()) {
        self.state = state
        self.reason = reason
        self.intent = intent
        self.nextMemory = nextMemory
        executionAuthorized = false
    }
}

public enum PolicyEngine {
    // Pure function: no clock, file system, IOKit, mutable singleton, or writes.
    // Preflight is independent of threshold policy and always returns no intent.
    public static func preflight(_ input: PolicyInput) -> PolicyDecision {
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

    // Memory is caller-owned, in-process simulation state, never a hardware acknowledgement.
    // A failed gate returns empty memory. Only the same settings may reuse a latch.
    public static func evaluate(_ input: PolicyInput, memory: PolicyMemory = .init()) -> PolicyDecision {
        let gate = preflight(input)
        guard gate.state == .readyForEvaluation,
              let snapshot = input.snapshot, let soc = snapshot.chargePercent,
              let charging = snapshot.isCharging else { return gate }

        let latch: ChargeLatch
        let reason: PolicyReason
        if soc <= Double(input.settings.limits.lower) {
            latch = .charging
            reason = .atOrBelowLowerLimit
        } else if soc >= Double(input.settings.limits.upper) {
            // P02-003 will introduce simulated active discharge. For now
            // even a discharge preference resolves to the non-discharge hold.
            latch = .holding
            reason = .atOrAboveUpperLimit
        } else if memory.settings == input.settings, let previous = memory.latch {
            latch = previous
            reason = previous == .charging ? .latchedCharging : .latchedHolding
        } else {
            latch = charging ? .charging : .holding
            reason = charging ? .initialObservedCharging : .initialObservedHolding
        }
        return PolicyDecision(state: latch == .charging ? .chargingAllowed : .holding,
            reason: reason, intent: latch == .charging ? .allowCharging : .inhibitCharging,
            nextMemory: PolicyMemory(settings: input.settings, latch: latch))
    }
}

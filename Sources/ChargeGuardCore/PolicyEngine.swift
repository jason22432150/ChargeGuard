import Foundation

// This engine accepts simulated snapshots only for active policy preview.
// Observed hardware, including IOKit data, cannot enable this path in P02.
public enum PolicyState: String, Encodable, Sendable {
    case systemManaged, monitorOnly, blocked, readyForEvaluation, chargingAllowed, holding, discharging, restorePending, thermalHold
}

public enum PolicyReason: String, Encodable, Sendable {
    case disabled, noSnapshot, staleSnapshot, unsupportedSource, hardwareControlUnavailable
    case noInternalBattery, batteryPresenceUnknown, invalidChargePercent, unknownPowerSource
    case unknownChargingState, onBattery, inconsistentPowerState, sleeping, simulationReady
    case atOrBelowLowerLimit, atOrAboveUpperLimit, latchedCharging, latchedHolding
    case initialObservedCharging, initialObservedHolding
    case adapterConnectionUnknown, adapterDisconnected, unownedBatterySupply
    case aboveLimitDischarge, dischargeContinuing, dischargeTargetReached
    case dischargeSettingsChanged, dischargeInterrupted, awaitingAdapterRestoration
    case thermalProtection, thermalDischargeInterrupted
}

public enum PolicyIntent: String, Encodable, Sendable {
    case none, allowCharging, inhibitCharging, forceDischarge, restoreAdapter
}

public struct PolicyInput: Sendable {
    public let settings: PolicySettings
    public let freshness: Freshness
    public let snapshot: BatterySnapshot?
    public let sleeping: Bool
    public let thermalSample: ThermalSample?
    public let monotonicNow: TimeInterval?

    public init(settings: PolicySettings, freshness: Freshness,
                snapshot: BatterySnapshot?, sleeping: Bool = false,
                thermalSample: ThermalSample? = nil, monotonicNow: TimeInterval? = nil) {
        self.settings = settings
        self.freshness = freshness
        self.snapshot = snapshot
        self.sleeping = sleeping
        self.thermalSample = thermalSample
        self.monotonicNow = monotonicNow
    }
}

public struct PolicyDecision: Encodable, Equatable, Sendable {
    public let state: PolicyState
    public let reason: PolicyReason
    public let intent: PolicyIntent
    public let executionAuthorized: Bool
    public let nextMemory: PolicyMemory
    public let thermal: ThermalAssessment

    fileprivate init(state: PolicyState, reason: PolicyReason,
                     intent: PolicyIntent = .none, nextMemory: PolicyMemory = .init(),
                     thermal: ThermalAssessment = .init(.disabled)) {
        self.state = state
        self.reason = reason
        self.intent = intent
        self.nextMemory = nextMemory
        self.thermal = thermal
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
        if snapshot.powerSource == .battery && charging {
            return decision(.blocked, .inconsistentPowerState)
        }
        if snapshot.source != .mock {
            return snapshot.powerSource == .battery ? decision(.monitorOnly, .onBattery)
                : decision(.monitorOnly, .hardwareControlUnavailable)
        }
        guard snapshot.adapterConnection != .unknown else {
            return decision(.blocked, .adapterConnectionUnknown)
        }
        if snapshot.adapterConnection == .disconnected {
            return snapshot.powerSource == .battery ? decision(.monitorOnly, .onBattery)
                : decision(.blocked, .inconsistentPowerState)
        }
        return decision(.readyForEvaluation, .simulationReady)
    }

    // Simulation-only desired state. Restore intents are not acknowledgements.
    public static func evaluate(_ input: PolicyInput, memory: PolicyMemory = .init()) -> PolicyDecision {
        let gate = preflight(input)
        // No mock intent or thermal ownership may cross into a real snapshot.
        if let snapshot = input.snapshot, snapshot.source != .mock { return gate }
        let thermal = ThermalPolicy.evaluate(input, memory: memory.thermal)
        func decorate(_ decision: PolicyDecision) -> PolicyDecision {
            .init(state: decision.state, reason: decision.reason, intent: decision.intent,
                  nextMemory: decision.nextMemory.withThermal(thermal.memory), thermal: thermal.assessment)
        }
        guard thermal.assessment.inhibitRequired else { return decorate(evaluateCharge(input, memory: memory)) }

        // Restore adapter first when owned discharge is interrupted. The separate
        // thermal assessment explicitly forbids charging throughout restoration.
        let owned = memory.latch == .discharging || memory.latch == .restoringAdapter
        if owned {
            if memory.latch == .restoringAdapter, gate.state == .readyForEvaluation,
               input.snapshot?.powerSource == .adapter {
                return decorate(.init(state: .thermalHold, reason: .thermalProtection, intent: .inhibitCharging,
                    nextMemory: PolicyMemory(settings: input.settings, latch: nil)))
            }
            return decorate(.init(state: .restorePending, reason: .thermalDischargeInterrupted, intent: .restoreAdapter,
                nextMemory: PolicyMemory(settings: input.settings, latch: .restoringAdapter)))
        }
        guard gate.state == .readyForEvaluation, let snapshot = input.snapshot,
              snapshot.powerSource == .adapter else { return decorate(gate.state == .readyForEvaluation
                  ? .init(state: .monitorOnly, reason: .unownedBatterySupply) : gate) }
        // Preserve the desired pre-thermal charge latch, not the observed
        // stopped-charging state induced by thermal hold.
        let previous = memory.settings == input.settings ? memory.latch : nil
        let saved: ChargeLatch = previous == .charging || previous == .holding
            ? (previous ?? .holding) : (snapshot.isCharging == true ? .charging : .holding)
        return decorate(.init(state: .thermalHold, reason: .thermalProtection, intent: .inhibitCharging,
            nextMemory: PolicyMemory(settings: input.settings, latch: saved)))
    }

    private static func evaluateCharge(_ input: PolicyInput, memory: PolicyMemory) -> PolicyDecision {
        let gate = preflight(input)
        // Never propagate simulated ownership to a real or unsupported source.
        if let snapshot = input.snapshot, snapshot.source != .mock { return gate }

        func restoration(_ reason: PolicyReason) -> PolicyDecision {
            .init(state: .restorePending, reason: reason, intent: .restoreAdapter,
                  nextMemory: PolicyMemory(settings: input.settings, latch: .restoringAdapter))
        }
        let ownsDischarge = memory.latch == .discharging
        let restoring = memory.latch == .restoringAdapter

        if restoring {
            // Only a fresh simulated observation of connected adapter supply
            // can leave this state. This is not real write acknowledgement.
            guard input.freshness == .fresh, !input.sleeping,
                  let snapshot = input.snapshot, snapshot.presence == .present,
                  snapshot.adapterConnection == .connected, snapshot.powerSource == .adapter,
                  snapshot.chargePercent != nil, snapshot.isCharging != nil else {
                return restoration(.awaitingAdapterRestoration)
            }
            if gate.state != .readyForEvaluation { return gate }
            // Complete the restore cycle in hold/allow, without restarting discharge
            // in the same evaluation, even if the SOC is still above target.
            let latch: ChargeLatch = (snapshot.chargePercent ?? 0) <= Double(input.settings.limits.lower)
                ? .charging : .holding
            return thresholdDecision(latch, reason: latch == .charging ? .atOrBelowLowerLimit : .latchedHolding,
                                     settings: input.settings)
        }
        if ownsDischarge {
            guard gate.state == .readyForEvaluation, let snapshot = input.snapshot,
                  let soc = snapshot.chargePercent else { return restoration(.dischargeInterrupted) }
            guard memory.settings == input.settings else { return restoration(.dischargeSettingsChanged) }
            guard soc > Double(input.settings.limits.upper) else { return restoration(.dischargeTargetReached) }
            return .init(state: .discharging, reason: .dischargeContinuing, intent: .forceDischarge,
                         nextMemory: PolicyMemory(settings: input.settings, latch: .discharging))
        }

        guard gate.state == .readyForEvaluation, let snapshot = input.snapshot,
              let soc = snapshot.chargePercent, let charging = snapshot.isCharging else { return gate }
        // Connected-but-on-battery is not proof that our policy caused it.
        guard snapshot.powerSource == .adapter else {
            return .init(state: .monitorOnly, reason: .unownedBatterySupply)
        }
        if soc <= Double(input.settings.limits.lower) {
            return thresholdDecision(.charging, reason: .atOrBelowLowerLimit, settings: input.settings)
        }
        if soc > Double(input.settings.limits.upper) && input.settings.aboveLimitMode == .discharge {
            return .init(state: .discharging, reason: .aboveLimitDischarge, intent: .forceDischarge,
                         nextMemory: PolicyMemory(settings: input.settings, latch: .discharging))
        }
        if soc >= Double(input.settings.limits.upper) {
            return thresholdDecision(.holding, reason: .atOrAboveUpperLimit, settings: input.settings)
        }
        if memory.settings == input.settings, let latch = memory.latch, latch == .charging || latch == .holding {
            return thresholdDecision(latch, reason: latch == .charging ? .latchedCharging : .latchedHolding,
                                     settings: input.settings)
        }
        return thresholdDecision(charging ? .charging : .holding,
            reason: charging ? .initialObservedCharging : .initialObservedHolding, settings: input.settings)
    }

    private static func thresholdDecision(_ latch: ChargeLatch, reason: PolicyReason,
                                          settings: PolicySettings) -> PolicyDecision {
        .init(state: latch == .charging ? .chargingAllowed : .holding,
              reason: reason, intent: latch == .charging ? .allowCharging : .inhibitCharging,
              nextMemory: PolicyMemory(settings: settings, latch: latch))
    }
}

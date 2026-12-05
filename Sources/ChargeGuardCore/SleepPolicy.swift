import Foundation

public enum SleepPhase: String, Encodable, Sendable {
    case awake, preparing, asleep, awaitingFreshSample, clockFault
}

public enum SleepEvent: String, Encodable, Sendable {
    case sample, prepare, didSleep, didWake
}

// Simulation envelope, stamped at acquisition by the caller, not at delivery.
// Generation is session-local and cannot be restored from persistent storage.
public struct SleepSample: Sendable {
    public let input: PolicyInput
    public let generation: Int
    public let acquiredAt: TimeInterval

    public init(input: PolicyInput, generation: Int, acquiredAt: TimeInterval) {
        self.input = input
        self.generation = generation
        self.acquiredAt = acquiredAt
    }
}

public enum SleepReason: String, Encodable, Sendable {
    case normalEvaluation, invalidSample, waitingForFreshSample, duplicateEvent
    case sleepMaintain, sleepInhibitCharging, sleepUpperLimit, sleepCriticalBattery
    case sleepThermalProtection, sleepDischargeInterrupted, sleepNoControl
    case enteredSleep, wakeRequiresNewSample, invalidClock, faultLatched
}

public struct SleepMemory: Encodable, Equatable, Sendable {
    public fileprivate(set) var phase: SleepPhase = .awake
    public fileprivate(set) var generation = 0
    public fileprivate(set) var wakeAt: TimeInterval?
    public fileprivate(set) var lastNow: TimeInterval?
    public fileprivate(set) var lastSampleAt: TimeInterval?
    public fileprivate(set) var policyMemory = PolicyMemory()
    public fileprivate(set) var lastSettings: PolicySettings?
    public init() {}

    // Only the safety coordinator may complete a pre-sleep restoration.
    // Do not run the ordinary awake charge policy or change the sleep phase.
    internal func observingPreparationRestoration(_ sample: SleepSample, now: TimeInterval)
        -> (memory: Self, thermal: ThermalAssessment)? {
        guard phase == .preparing, sample.generation == generation,
              sample.acquiredAt.isFinite, sample.acquiredAt >= 0,
              sample.acquiredAt <= now, now - sample.acquiredAt <= SleepPolicy.maxSampleAge,
              wakeAt.map({ sample.acquiredAt >= $0 }) ?? true,
              lastSampleAt.map({ sample.acquiredAt >= $0 }) ?? true,
              sample.input.settings == lastSettings,
              sample.input.freshness == .fresh, !sample.input.sleeping,
              let snapshot = sample.input.snapshot, snapshot.source == .mock,
              snapshot.powerSource == .adapter,
              snapshot.adapterConnection == .connected,
              PolicyEngine.preflight(sample.input).state == .readyForEvaluation else { return nil }
        let temperature = sample.input.thermalSample.flatMap { t -> ThermalSample? in
            guard wakeAt.map({ t.acquiredAt >= $0 }) ?? true else { return nil }
            return t
        }
        let input = PolicyInput(settings: sample.input.settings, freshness: .fresh,
            snapshot: snapshot, thermalSample: temperature, monotonicNow: now)
        let evaluated = ThermalPolicy.evaluate(input, memory: policyMemory.thermal)
        var copy = self
        copy.lastSampleAt = sample.acquiredAt
        copy.policyMemory = .init(settings: nil, latch: nil, thermal: evaluated.memory)
        return (copy, evaluated.assessment)
    }

    // The coordinator owns restoration until explicit feedback AND a new observation.
    internal func retainingRestoration() -> Self {
        var copy = self
        copy.policyMemory = PolicyMemory(settings: lastSettings, latch: .restoringAdapter,
                                         thermal: policyMemory.thermal)
        return copy
    }
}

public struct SleepDecision: Encodable, Equatable, Sendable {
    public let reason: SleepReason
    public let intent: PolicyIntent
    public let thermalInhibitRequired: Bool
    public let policyDecision: PolicyDecision?
    public let nextMemory: SleepMemory
    public let executionAuthorized = false
}

public enum SleepPolicy {
    public static let maxSampleAge: TimeInterval = 60

    // Pure simulator. Events must be delivered serially; stamps are not
    // authenticated hardware observations. No sleep assertions or IOKit writes.
    public static func advance(_ event: SleepEvent, sample: SleepSample? = nil,
                               memory: SleepMemory = .init(), now: TimeInterval) -> SleepDecision {
        var state = memory
        func output(_ reason: SleepReason, intent: PolicyIntent = .none,
                    thermal: Bool? = nil, policy: PolicyDecision? = nil) -> SleepDecision {
            .init(reason: reason, intent: intent,
                  thermalInhibitRequired: thermal ?? state.policyMemory.thermal.holding,
                  policyDecision: policy, nextMemory: state)
        }
        guard state.phase != .clockFault else { return output(.faultLatched) }
        guard now.isFinite, now >= 0, state.lastNow.map({ now >= $0 }) ?? true else {
            state.phase = .clockFault
            return output(.invalidClock)
        }
        state.lastNow = now

        func ownsDischarge() -> Bool {
            state.policyMemory.latch == .discharging || state.policyMemory.latch == .restoringAdapter
        }
        func invalidateForSleep(resetSampleWatermark: Bool = true) {
            let pendingRestore = ownsDischarge()
            var thermal = state.policyMemory.thermal
            if let settings = state.lastSettings {
                let unavailable = PolicyInput(settings: settings, freshness: .unavailable,
                                               snapshot: nil, sleeping: true, monotonicNow: now)
                thermal = ThermalPolicy.evaluate(unavailable, memory: thermal).memory
            }
            state.policyMemory = PolicyMemory(settings: pendingRestore ? state.lastSettings : nil,
                latch: pendingRestore ? .restoringAdapter : nil, thermal: thermal)
            if resetSampleWatermark { state.lastSampleAt = nil }
        }

        // Accept only samples from the current acquisition epoch and never
        // carry a pre-wake temperature into a new battery snapshot.
        func validated(_ candidate: SleepSample?) -> PolicyInput? {
            guard let candidate, candidate.generation == state.generation,
                  candidate.acquiredAt.isFinite, candidate.acquiredAt >= 0,
                  now >= candidate.acquiredAt, now - candidate.acquiredAt <= maxSampleAge,
                  state.wakeAt.map({ candidate.acquiredAt >= $0 }) ?? true,
                  state.lastSampleAt.map({ candidate.acquiredAt >= $0 }) ?? true,
                  candidate.input.freshness == .fresh, !candidate.input.sleeping,
                  candidate.input.snapshot != nil else { return nil }
            let input = candidate.input
            let temperature = input.thermalSample.flatMap { t -> ThermalSample? in
                guard state.wakeAt.map({ t.acquiredAt >= $0 }) ?? true else { return nil }
                return t
            }
            return PolicyInput(settings: input.settings, freshness: .fresh, snapshot: input.snapshot,
                               thermalSample: temperature, monotonicNow: now)
        }

        switch event {
        case .didSleep:
            guard state.phase != .asleep else { return output(.duplicateEvent) }
            invalidateForSleep()
            state.phase = .asleep
            return output(.enteredSleep)

        case .didWake:
            // Also accept wake without prepare/didSleep, e.g. missed event.
            // A duplicate while waiting does not invalidate the newly issued epoch.
            guard state.phase != .awaitingFreshSample else { return output(.duplicateEvent) }
            guard state.generation < Int.max else {
                state.phase = .clockFault
                return output(.invalidClock)
            }
            invalidateForSleep()
            state.generation += 1
            state.wakeAt = now
            state.phase = .awaitingFreshSample
            return output(.wakeRequiresNewSample)

        case .prepare:
            guard state.phase == .awake || state.phase == .awaitingFreshSample else {
                return output(.duplicateEvent)
            }
            let input = validated(sample)
            // Even an invalid live-source sample must not inherit mock ownership.
            if let source = sample?.input.snapshot?.source, source != .mock {
                state.policyMemory = .init()
            }
            let pendingRestore = ownsDischarge()
            state.phase = .preparing
            guard let input, let snapshot = input.snapshot, snapshot.source == .mock else {
                invalidateForSleep()
                return output(pendingRestore ? .sleepDischargeInterrupted : .sleepNoControl,
                              intent: pendingRestore ? .restoreAdapter : .none)
            }
            state.lastSettings = input.settings
            let thermal = ThermalPolicy.evaluate(input, memory: state.policyMemory.thermal)
            state.policyMemory = state.policyMemory.withThermal(thermal.memory)
            let gate = PolicyEngine.preflight(input)
            if pendingRestore {
                state.policyMemory = PolicyMemory(settings: input.settings, latch: .restoringAdapter,
                                                  thermal: thermal.memory)
                return output(.sleepDischargeInterrupted, intent: .restoreAdapter,
                              thermal: thermal.assessment.inhibitRequired)
            }
            // Do not retain a normal charge latch across the sleep boundary.
            state.policyMemory = PolicyMemory(settings: nil, latch: nil, thermal: thermal.memory)
            guard gate.state == .readyForEvaluation, snapshot.powerSource == .adapter,
                  let soc = snapshot.chargePercent else {
                return output(.sleepNoControl, thermal: thermal.assessment.inhibitRequired)
            }
            if thermal.assessment.inhibitRequired {
                return output(.sleepThermalProtection, intent: .inhibitCharging, thermal: true)
            }
            // A critical battery takes precedence over the optional sleep stop,
            // but never over an active thermal prohibition or invalid telemetry.
            if soc <= LowBatteryPolicy.criticalPercent {
                return output(.sleepCriticalBattery, intent: .allowCharging)
            }
            if soc >= Double(input.settings.limits.upper) {
                return output(.sleepUpperLimit, intent: .inhibitCharging)
            }
            if input.settings.sleepChargingMode == .inhibitCharging {
                return output(.sleepInhibitCharging, intent: .inhibitCharging)
            }
            // Maintain means no new command, not a promise of an enforced cap.
            return output(.sleepMaintain)

        case .sample:
            guard state.phase == .awake || state.phase == .awaitingFreshSample else {
                return output(.waitingForFreshSample)
            }
            // Real or unsupported observations never carry simulated ownership.
            if let source = sample?.input.snapshot?.source, source != .mock {
                state.policyMemory = .init()
            }
            guard let input = validated(sample), let sample else {
                // On awake invalid telemetry, invalidate normal policy memory;
                // keep a pending simulated restoration rather than losing it.
                invalidateForSleep(resetSampleWatermark: false)
                return output(state.phase == .awaitingFreshSample ? .waitingForFreshSample : .invalidSample,
                              intent: state.phase == .awake && ownsDischarge() ? .restoreAdapter : .none)
            }
            state.lastSampleAt = sample.acquiredAt
            state.lastSettings = input.settings
            state.phase = .awake
            let decision = PolicyEngine.evaluate(input, memory: state.policyMemory)
            state.policyMemory = decision.nextMemory
            return output(.normalEvaluation, intent: decision.intent,
                          thermal: decision.thermal.inhibitRequired, policy: decision)
        }
    }
}

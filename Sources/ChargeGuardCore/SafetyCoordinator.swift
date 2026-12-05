import Foundation

public enum SafetyEvent: String, Encodable, Sendable {
    case sample, prepare, didSleep, didWake, tick

    fileprivate var sleepEvent: SleepEvent? {
        switch self {
        case .sample: return .sample
        case .prepare: return .prepare
        case .didSleep: return .didSleep
        case .didWake: return .didWake
        case .tick: return nil
        }
    }
}

public enum SafetyStatus: String, Encodable, Sendable {
    case normal, suspended, recovering, awaitingObservation, fault
}

public enum SafetyReason: String, Encodable, Sendable {
    case evaluated, noNewDecision, simulationDisabled, foreignSource
    case invalidClock, sleepFault, recoveryFault, faultLatched
    case recoveryInProgress, recoveryDeferred, waitingForObservation
    case recoveryVerified, observationTimeout, thermalConstraintEscalated
    case invalidIntent, recoveryInterruptedBySleep
}

public struct SafetyMemory: Encodable, Equatable, Sendable {
    public fileprivate(set) var sleep = SleepMemory()
    public fileprivate(set) var recovery = RecoveryMemory()
    public fileprivate(set) var fault: SafetyReason?
    public fileprivate(set) var confirmedAt: TimeInterval?
    public fileprivate(set) var lastNow: TimeInterval?
    public init() {}
}

// Only the top-level intent and attempt are outputs. Trace is explanatory;
// consumers must never execute an underlying proposal as a second command.
public struct DecisionTrace: Encodable, Equatable, Sendable {
    public let event: SafetyEvent
    public let sleepReason: SleepReason?
    public let policyReason: PolicyReason?
    public let proposedIntent: PolicyIntent?
    public let recoveryReason: RecoveryReason?
}

public struct SafetyDecision: Encodable, Equatable, Sendable {
    public let status: SafetyStatus
    public let reason: SafetyReason
    public let intent: PolicyIntent
    public let recoveryAttempt: RecoveryAttempt?
    public let inhibitCharging: Bool
    public let trace: DecisionTrace
    public let nextMemory: SafetyMemory
    public let executionAuthorized = false
}

public enum SafetyCoordinator {
    public static let observationTimeout: TimeInterval = 10

    // Pure mock-only coordinator. A caller owns one serial in-memory session.
    // No scheduler, hardware, trusted IPC, durable ownership or real execution.
    public static func advance(_ event: SafetyEvent, sample: SleepSample? = nil,
                               memory: SafetyMemory = .init(), now: TimeInterval,
                               feedback: RecoveryFeedback? = nil,
                               simulationAllowed: Bool = false) -> SafetyDecision {
        var state = memory
        var proposal: SleepDecision?
        var recoveryReason: RecoveryReason?
        var thermal = state.sleep.policyMemory.thermal.holding || state.recovery.inhibitCharging
        func output(_ status: SafetyStatus, _ reason: SafetyReason,
                    intent: PolicyIntent = .none, attempt: RecoveryAttempt? = nil) -> SafetyDecision {
            .init(status: status, reason: reason, intent: intent, recoveryAttempt: attempt,
                  inhibitCharging: thermal,
                  trace: .init(event: event, sleepReason: proposal?.reason,
                               policyReason: proposal?.policyDecision?.reason,
                               proposedIntent: proposal?.intent, recoveryReason: recoveryReason),
                  nextMemory: state)
        }
        func fault(_ reason: SafetyReason) -> SafetyDecision {
            state.fault = reason
            return output(.fault, reason)
        }

        guard state.fault == nil else { return output(.fault, .faultLatched) }
        guard simulationAllowed else { return fault(.simulationDisabled) }
        if let source = sample?.input.snapshot?.source, source != .mock {
            return fault(.foreignSource)
        }
        guard now.isFinite, now >= 0, state.lastNow.map({ now >= $0 }) ?? true else {
            return fault(.invalidClock)
        }
        state.lastNow = now

        let wasRecovering = state.recovery.status != .idle
        if wasRecovering {
            state.sleep = state.sleep.retainingRestoration()
        }
        if let event = event.sleepEvent {
            let decision = SleepPolicy.advance(event, sample: sample, memory: state.sleep, now: now)
            proposal = decision
            state.sleep = decision.nextMemory
            thermal = decision.thermalInhibitRequired || state.recovery.inhibitCharging
        }
        guard state.sleep.phase != .clockFault else { return fault(.sleepFault) }
        guard state.recovery.status != .fault else { return fault(.recoveryFault) }

        let needsRestore = wasRecovering || proposal?.intent == .restoreAdapter ||
            state.sleep.policyMemory.latch == .restoringAdapter
        if needsRestore {
            state.sleep = state.sleep.retainingRestoration()
            // A command issued without a thermal restriction cannot be confirmed
            // as meeting a newly stricter requirement. Until an atomic cancellation/
            // replacement protocol exists, fail closed instead of pretending success.
            if thermal && !state.recovery.inhibitCharging &&
                (state.recovery.status == .awaitingConfirmation || state.recovery.status == .completed) {
                return fault(.thermalConstraintEscalated)
            }
            let request = RecoveryRequest(operation: .restoreAdapter, inhibitCharging: thermal)

            // No new dispatch during sleep or while awaiting a post-wake sample.
            // Invalidate an in-flight attempt at sleep/wake boundary so that an
            // old acknowledgement cannot complete after the system wakes.
            if event == .didSleep || event == .didWake {
                if state.recovery.status == .awaitingConfirmation,
                   let id = state.recovery.attemptID {
                    let interrupted = RecoveryController.advance(request: request, memory: state.recovery,
                        now: now, feedback: .init(attemptID: id, operation: .restoreAdapter, outcome: .failed),
                        simulationAllowed: true)
                    state.recovery = interrupted.nextMemory
                    recoveryReason = interrupted.reason
                    if state.recovery.status == .fault { return fault(.recoveryFault) }
                    return output(.suspended, .recoveryInterruptedBySleep)
                }
                return output(.suspended, .recoveryDeferred)
            }
            // While still preparing, finish only the already-dispatched
            // restoration. Ordinary samples cannot run awake policy here.
            // No retry/new dispatch is allowed on this path.
            if state.sleep.phase == .preparing && event != .prepare {
                if state.recovery.status == .awaitingConfirmation && event == .tick {
                    let d = RecoveryController.advance(request: request, memory: state.recovery,
                        now: now, feedback: feedback, simulationAllowed: true)
                    state.recovery = d.nextMemory
                    recoveryReason = d.reason
                    if d.nextMemory.status == .completed {
                        state.confirmedAt = now
                        return output(.awaitingObservation, .waitingForObservation)
                    }
                    guard d.nextMemory.status == .awaitingConfirmation, d.dispatch == nil else {
                        return fault(.recoveryFault)
                    }
                    return output(.recovering, .recoveryInProgress)
                }
                if state.recovery.status == .completed {
                    guard let confirmedAt = state.confirmedAt else { return fault(.recoveryFault) }
                    if now - confirmedAt >= observationTimeout { return fault(.observationTimeout) }
                    if event == .sample, let sample, sample.acquiredAt > confirmedAt,
                       let observed = state.sleep.observingPreparationRestoration(sample, now: now) {
                        thermal = thermal || observed.thermal.inhibitRequired
                        if thermal && !state.recovery.inhibitCharging { return fault(.thermalConstraintEscalated) }
                        if !thermal || sample.input.snapshot?.isCharging == false {
                            let reset = RecoveryController.advance(request: nil, memory: state.recovery,
                                now: now, simulationAllowed: true)
                            state.recovery = reset.nextMemory
                            recoveryReason = reset.reason
                            state.confirmedAt = nil
                            state.sleep = observed.memory
                            return output(.normal, .recoveryVerified)
                        }
                    }
                    return output(.awaitingObservation, .waitingForObservation)
                }
                return output(.suspended, .recoveryDeferred)
            }
            guard state.sleep.phase == .awake ||
                    (state.sleep.phase == .preparing && event == .prepare && proposal?.reason != .duplicateEvent) else {
                return output(.suspended, .recoveryDeferred)
            }

            if state.recovery.status == .completed {
                guard let confirmedAt = state.confirmedAt else { return fault(.recoveryFault) }
                if now - confirmedAt >= observationTimeout { return fault(.observationTimeout) }
                // The evidence must be a NEW, accepted, current-generation sample
                // acquired strictly after explicit acknowledgement, not delivery time.
                if event == .sample, let proposal, proposal.reason == .normalEvaluation,
                   let sample, sample.acquiredAt > confirmedAt,
                   let snapshot = sample.input.snapshot,
                   snapshot.presence == .present, snapshot.adapterConnection == .connected,
                   snapshot.powerSource == .adapter, snapshot.chargePercent != nil,
                   let charging = snapshot.isCharging, !thermal || !charging {
                    let reset = RecoveryController.advance(request: nil, memory: state.recovery,
                        now: now, simulationAllowed: true)
                    state.recovery = reset.nextMemory
                    recoveryReason = reset.reason
                    state.confirmedAt = nil
                    // Discard the restoration latch only after both conditions.
                    state.sleep = proposal.nextMemory
                    return output(.normal, .recoveryVerified)
                }
                return output(.awaitingObservation, .waitingForObservation)
            }

            // Feedback only applies to an attempt already outstanding before
            // this event. A new dispatch cannot acknowledge itself.
            let acceptedFeedback = state.recovery.status == .awaitingConfirmation ? feedback : nil
            let recovery = RecoveryController.advance(request: request, memory: state.recovery,
                now: now, feedback: acceptedFeedback, simulationAllowed: true)
            state.recovery = recovery.nextMemory
            recoveryReason = recovery.reason
            thermal = thermal || state.recovery.inhibitCharging
            if state.recovery.status == .fault { return fault(.recoveryFault) }
            if state.recovery.status == .completed {
                state.confirmedAt = now
                return output(.awaitingObservation, .waitingForObservation)
            }
            return output(.recovering, .recoveryInProgress,
                          intent: recovery.dispatch == nil ? .none : .restoreAdapter,
                          attempt: recovery.dispatch)
        }

        guard let proposal else {
            return output(state.sleep.phase == .awake ? .normal : .suspended, .noNewDecision)
        }
        let intent = proposal.intent
        if intent == .none {
            let status: SafetyStatus = state.sleep.phase == .awake ? .normal : .suspended
            return output(status, .evaluated)
        }
        // Defense in depth: ordinary intents require a validated mock proposal;
        // force discharge is never allowed during sleep preparation or low SOC.
        guard let sample, sample.input.snapshot?.source == .mock,
              sample.input.settings.enabled, sample.input.freshness == .fresh,
              state.sleep.phase == .awake || (event == .prepare && state.sleep.phase == .preparing) else {
            return fault(.invalidIntent)
        }
        if thermal && (intent == .allowCharging || intent == .forceDischarge) {
            return fault(.invalidIntent)
        }
        if intent == .forceDischarge {
            guard event == .sample, state.sleep.phase == .awake,
                  proposal.policyDecision?.lowBattery.forceDischargeProhibited == false else {
                return fault(.invalidIntent)
            }
        }
        return output(state.sleep.phase == .awake ? .normal : .suspended, .evaluated, intent: intent)
    }
}

import Foundation

public enum SimulationScenario: String, CaseIterable, Encodable, Sendable {
    case hysteresis, dischargeRecovery, thermalConflict, recoveryTimeout, sleepWake, thermalEscalation
}

public struct ScenarioRecord: Encodable, Equatable, Sendable {
    public let label: String
    public let time: TimeInterval
    public let soc: Double?
    public let status: SafetyStatus
    public let reason: SafetyReason
    public let intent: PolicyIntent
    public let inhibitCharging: Bool
    public let attempt: RecoveryAttempt?
    public let trace: DecisionTrace
    public let executionAuthorized = false
}

public struct ScenarioReport: Encodable, Equatable, Sendable {
    public let schemaVersion = 1
    public let scenario: SimulationScenario
    public let simulated = true
    public let executionAuthorized = false
    public let records: [ScenarioRecord]
    public let violations: [String]
    public var passed: Bool { violations.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, scenario, simulated, executionAuthorized, records, violations, passed
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(scenario, forKey: .scenario)
        try c.encode(simulated, forKey: .simulated)
        try c.encode(executionAuthorized, forKey: .executionAuthorized)
        try c.encode(records, forKey: .records)
        try c.encode(violations, forKey: .violations)
        try c.encode(passed, forKey: .passed)
    }
}

private enum MockResponse {
    case none, confirm, fail, wrongID
}

// A scripted acknowledgement source, NOT a physical battery simulator.
// Power-source readback comes independently from the scenario fixtures.
private struct MockExecutor {
    var outstanding: RecoveryAttempt?
    mutating func feedback(_ response: MockResponse) -> RecoveryFeedback? {
        guard let attempt = outstanding else { return nil }
        switch response {
        case .none: return nil
        case .confirm, .fail, .wrongID:
            return RecoveryFeedback(attemptID: response == .wrongID ? -1 : attempt.id,
                operation: attempt.operation, outcome: response == .fail ? .failed : .confirmed)
        }
    }
}

private struct FixtureStep {
    let label: String
    let time: TimeInterval
    let event: SafetyEvent
    let sample: SleepSample?
    let response: MockResponse
    let expected: PolicyIntent
    let status: SafetyStatus
    let reason: SafetyReason?
    init(_ label: String, _ time: TimeInterval, _ event: SafetyEvent = .sample,
         sample: SleepSample? = nil, response: MockResponse = .none,
         expected: PolicyIntent = .none, status: SafetyStatus = .normal,
         reason: SafetyReason? = nil) {
        self.label = label; self.time = time; self.event = event
        self.sample = sample; self.response = response; self.expected = expected
        self.status = status; self.reason = reason
    }
}

public enum ScenarioRunner {
    private static func sample(_ soc: Double, _ time: Double, discharge: Bool = false,
                               charging: Bool = false, power: PowerSource = .adapter,
                               thermal: Bool = false, temp: Double = 35,
                               generation: Int = 0) -> SleepSample {
        let thermalSettings: ThermalSettings
        do { thermalSettings = try ThermalSettings(enabled: thermal) }
        catch { preconditionFailure("Invalid built-in simulation settings") }
        let settings = PolicySettings(enabled: true, limits: PolicySettings.defaults().limits,
            aboveLimitMode: discharge ? .discharge : .maintain, thermal: thermalSettings)
        let battery = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: time),
            source: .mock, presence: .present, powerSource: power, chargePercent: soc,
            isCharging: charging, adapterConnection: .connected)
        return .init(input: .init(settings: settings, freshness: .fresh, snapshot: battery,
            thermalSample: thermal ? ThermalSample(celsius: temp, acquiredAt: time) : nil),
            generation: generation, acquiredAt: time)
    }

    private static func fixture(_ scenario: SimulationScenario) -> [FixtureStep] {
        switch scenario {
        case .hysteresis:
            return [
                .init("lower-boundary", 0, sample: sample(25, 0), expected: .allowCharging),
                .init("in-band-charging", 1, sample: sample(79, 1), expected: .allowCharging),
                .init("upper-boundary", 2, sample: sample(80, 2), expected: .inhibitCharging),
                .init("small-drop", 3, sample: sample(79, 3), expected: .inhibitCharging),
                .init("lower-reached", 4, sample: sample(25, 4), expected: .allowCharging)
            ]
        case .dischargeRecovery:
            return [
                .init("start", 0, sample: sample(95, 0, discharge: true), expected: .forceDischarge),
                .init("target", 1, sample: sample(80, 1, discharge: true, power: .battery),
                    expected: .restoreAdapter, status: .recovering),
                .init("readback-without-ack", 2, sample: sample(79, 2, discharge: true), status: .recovering),
                .init("wrong-ack", 3, .tick, response: .wrongID, status: .recovering),
                .init("ack", 4, .tick, response: .confirm, status: .awaitingObservation),
                .init("post-ack-readback", 5, sample: sample(79, 5, discharge: true), reason: .recoveryVerified),
                .init("resume", 6, sample: sample(25, 6, discharge: true), expected: .allowCharging)
            ]
        case .thermalConflict:
            return [
                .init("low-hot", 0, sample: sample(10, 0, charging: true, thermal: true, temp: 41), expected: .inhibitCharging),
                .init("cool-start", 1, sample: sample(10, 1, thermal: true, temp: 37), expected: .inhibitCharging),
                .init("cool-60", 61, sample: sample(10, 61, thermal: true, temp: 37), expected: .inhibitCharging),
                .init("cool-120", 121, sample: sample(10, 121, thermal: true, temp: 37), expected: .allowCharging)
            ]
        case .recoveryTimeout:
            return [
                .init("start", 0, sample: sample(95, 0, discharge: true), expected: .forceDischarge),
                .init("restore-1", 1, sample: sample(80, 1, discharge: true, power: .battery),
                    expected: .restoreAdapter, status: .recovering),
                .init("failure-1", 2, .tick, response: .fail, status: .recovering),
                .init("restore-2", 4, .tick, expected: .restoreAdapter, status: .recovering),
                .init("timeout-2", 9, .tick, status: .recovering),
                .init("restore-3", 13, .tick, expected: .restoreAdapter, status: .recovering),
                .init("timeout-3", 18, .tick, status: .fault, reason: .recoveryFault),
                .init("fault-latched", 19, sample: sample(10, 19), status: .fault, reason: .faultLatched)
            ]
        case .sleepWake:
            return [
                .init("start", 0, sample: sample(95, 0, discharge: true), expected: .forceDischarge),
                .init("prepare", 1, .prepare, sample: sample(94, 1, discharge: true, power: .battery),
                    expected: .restoreAdapter, status: .recovering),
                .init("sleep", 2, .didSleep, response: .confirm, status: .suspended),
                .init("sleep-tick", 3, .tick, status: .suspended),
                .init("wake", 10, .didWake, status: .suspended),
                .init("old-generation", 11, sample: sample(80, 11, discharge: true), status: .suspended),
                .init("current-generation", 12, sample: sample(80, 12, discharge: true, generation: 1),
                    response: .confirm, expected: .restoreAdapter, status: .recovering),
                .init("new-ack", 13, .tick, response: .confirm, status: .awaitingObservation),
                .init("readback", 14, sample: sample(79, 14, discharge: true, generation: 1), reason: .recoveryVerified)
            ]
        case .thermalEscalation:
            return [
                .init("start", 0, sample: sample(95, 0, discharge: true, thermal: true), expected: .forceDischarge),
                .init("restore", 1, sample: sample(80, 1, discharge: true, power: .battery, thermal: true),
                    expected: .restoreAdapter, status: .recovering),
                .init("hot-after-dispatch", 2, sample: sample(79, 2, discharge: true, thermal: true, temp: 41),
                    response: .confirm, status: .fault, reason: .thermalConstraintEscalated),
                .init("latched", 3, .tick, status: .fault, reason: .faultLatched)
            ]
        }
    }

    public static func run(_ scenario: SimulationScenario) -> ScenarioReport {
        var memory = SafetyMemory()
        var executor = MockExecutor()
        var records: [ScenarioRecord] = []
        var violations: [String] = []
        var lastAttemptID = 0
        for step in fixture(scenario) {
            let feedback = executor.feedback(step.response)
            let d = SafetyCoordinator.advance(step.event, sample: step.sample, memory: memory,
                now: step.time, feedback: feedback, simulationAllowed: true)
            func check(_ condition: Bool, _ message: String) {
                if !condition { violations.append(step.label + ": " + message) }
            }
            check(d.intent == step.expected, "unexpected intent")
            check(d.status == step.status, "unexpected status")
            if let reason = step.reason { check(d.reason == reason, "unexpected reason") }
            check(!d.executionAuthorized, "real execution authorized")
            check(d.status != .fault || (d.intent == .none && d.recoveryAttempt == nil), "operation in fault")
            check(!d.inhibitCharging || (d.intent != .allowCharging && d.intent != .forceDischarge), "thermal conflict")
            check((d.intent == .restoreAdapter) == (d.recoveryAttempt != nil), "restore without matching attempt")
            if d.intent == .forceDischarge {
                check(step.event == .sample && d.nextMemory.sleep.phase == .awake, "discharge outside awake sample")
                check((step.sample?.input.snapshot?.chargePercent ?? 0) > LowBatteryPolicy.lowPercent, "low battery discharge")
            }
            if let attempt = d.recoveryAttempt {
                check(attempt.id > lastAttemptID, "attempt ID reused")
                check(attempt.number <= RecoveryController.maximumAttempts, "retry budget exceeded")
                check(attempt.inhibitCharging == d.inhibitCharging, "restore constraint mismatch")
                lastAttemptID = attempt.id
                executor.outstanding = attempt
            }
            if d.nextMemory.sleep.phase == .asleep || d.nextMemory.sleep.phase == .awaitingFreshSample {
                check(d.intent == .none && d.recoveryAttempt == nil, "operation without awake sample")
            }
            if memory.fault != nil { check(d.status == .fault, "fault escaped") }
            memory = d.nextMemory
            records.append(.init(label: step.label, time: step.time,
                soc: step.sample?.input.snapshot?.chargePercent, status: d.status, reason: d.reason,
                intent: d.intent, inhibitCharging: d.inhibitCharging, attempt: d.recoveryAttempt, trace: d.trace))
        }
        return .init(scenario: scenario, records: records, violations: violations)
    }
}

#if os(macOS)
import Foundation

public enum NativeTargetRegistrationState: String, Encodable, Equatable, Sendable {
    case registered
    case notRegistered
    case unknown
}

public enum NativeTargetAdapterSource: String, Encodable, Equatable, Sendable {
    case mock
}

public enum NativeTargetCapability: String, CaseIterable, Encodable, Sendable {
    case readTarget
    case registerTarget
    case restoreOriginalTarget
}

public struct NativeTargetAdapterDescriptor: Encodable, Equatable, Sendable {
    public let identifier: String
    public let revision: String
    public let source: NativeTargetAdapterSource
    public let capabilities: [NativeTargetCapability]
    public let productionAvailable: Bool
    public let executionAuthorized: Bool

    fileprivate init(identifier: String, revision: String, source: NativeTargetAdapterSource,
                     capabilities: [NativeTargetCapability]) {
        self.identifier = identifier
        self.revision = revision
        self.source = source
        self.capabilities = capabilities
        self.productionAvailable = false
        self.executionAuthorized = false
    }
}

public struct NativeTargetReadback: Encodable, Equatable, Sendable {
    public let host: NativeHostBinding
    public let preferenceState: NativeLimitPreferenceState
    public let registration: NativeTargetRegistrationState
    public let acquiredAt: TimeInterval
    public let sequence: Int
    public let backendID: String
    public let backendRevision: String
    public let source: NativeTargetAdapterSource
    public let physicalMachineVerified: Bool
    public let executionAuthorized: Bool

    fileprivate init(host: NativeHostBinding, preferenceState: NativeLimitPreferenceState,
                     registration: NativeTargetRegistrationState, acquiredAt: TimeInterval,
                     sequence: Int, backendID: String, backendRevision: String,
                     source: NativeTargetAdapterSource) {
        self.host = host
        self.preferenceState = preferenceState
        self.registration = registration
        self.acquiredAt = acquiredAt
        self.sequence = sequence
        self.backendID = backendID
        self.backendRevision = backendRevision
        self.source = source
        self.physicalMachineVerified = false
        self.executionAuthorized = false
    }
}

public enum NativeTargetOperation: String, Encodable, Equatable, Sendable {
    case registerTarget
    case restoreOriginalTarget
}

public enum NativeTargetAcknowledgementStatus: String, Encodable, Equatable, Sendable {
    case acknowledged
    case rejected
    case uncertain
}

public struct NativeTargetAcknowledgement: Encodable, Equatable, Sendable {
    public let operation: NativeTargetOperation
    public let status: NativeTargetAcknowledgementStatus
    public let requestedState: NativeLimitPreferenceState
    public let acknowledgedAt: TimeInterval
    public let sequence: Int
    public let backendID: String
    public let backendRevision: String
    public let source: NativeTargetAdapterSource
    public let executionAuthorized: Bool

    fileprivate init(operation: NativeTargetOperation, requestedState: NativeLimitPreferenceState,
                     acknowledgedAt: TimeInterval, sequence: Int, backendID: String,
                     backendRevision: String, source: NativeTargetAdapterSource) {
        self.operation = operation
        self.status = .acknowledged
        self.requestedState = requestedState
        self.acknowledgedAt = acknowledgedAt
        self.sequence = sequence
        self.backendID = backendID
        self.backendRevision = backendRevision
        self.source = source
        self.executionAuthorized = false
    }
}

public enum NativeTargetAdapterError: Error, Equatable, Sendable {
    case simulationRequired
    case invalidClock
    case invalidTarget
    case hostMismatch
    case staleObservation
    case stateMismatch
    case registrationRejected
    case restoreRejected
    case productionUnavailable
}

public protocol NativeTargetAdapter {
    var descriptor: NativeTargetAdapterDescriptor { get }

    func readTarget(host: NativeHostBinding, now: TimeInterval) throws -> NativeTargetReadback

    func registerTarget(_ targetState: NativeLimitPreferenceState,
                        expectedCurrentState: NativeLimitPreferenceState,
                        basedOn observation: NativeTargetReadback,
                        host: NativeHostBinding,
                        now: TimeInterval) throws -> NativeTargetAcknowledgement

    func restoreOriginalTarget(_ originalState: NativeLimitPreferenceState,
                               expectedCurrentState: NativeLimitPreferenceState,
                               basedOn observation: NativeTargetReadback,
                               host: NativeHostBinding,
                               now: TimeInterval) throws -> NativeTargetAcknowledgement
}

public enum MockNativeTargetFault: String, Encodable, Sendable {
    case none
    case rejectRegistration
    case registrationReadbackMismatch
    case rejectRestore
    case restoreReadbackMismatch
}

public final class MockNativeTargetAdapter: NativeTargetAdapter {
    public static let observationWindow: TimeInterval = 10
    public static let supportedTargetRange = 80...100

    public let descriptor = NativeTargetAdapterDescriptor(
        identifier: "mock-poweruiagent-native-target",
        revision: "CG-P08-006-mock-v1",
        source: .mock,
        capabilities: NativeTargetCapability.allCases
    )

    private let lock = NSLock()
    private let hostBinding: NativeHostBinding
    private let simulationAllowed: Bool
    private let fault: MockNativeTargetFault
    private var currentState: NativeLimitPreferenceState
    private var registration: NativeTargetRegistrationState
    private var sequence = 0
    private var lastNow: TimeInterval?
    private var lastReadback: NativeTargetReadback?

    public init(host: NativeHostBinding, initialState: NativeLimitPreferenceState,
                simulationAllowed: Bool = false, fault: MockNativeTargetFault = .none) {
        hostBinding = host
        currentState = initialState
        registration = Self.registrationState(for: initialState)
        self.simulationAllowed = simulationAllowed
        self.fault = fault
    }

    public func readTarget(host: NativeHostBinding, now: TimeInterval) throws -> NativeTargetReadback {
        lock.lock()
        defer { lock.unlock() }
        try requireSimulation()
        try validateClock(now)
        guard host == hostBinding else { throw NativeTargetAdapterError.hostMismatch }
        let value = NativeTargetReadback(host: hostBinding, preferenceState: currentState,
            registration: registration, acquiredAt: now, sequence: sequence,
            backendID: descriptor.identifier, backendRevision: descriptor.revision, source: .mock)
        lastReadback = value
        return value
    }

    public func registerTarget(_ targetState: NativeLimitPreferenceState,
                               expectedCurrentState: NativeLimitPreferenceState,
                               basedOn observation: NativeTargetReadback,
                               host: NativeHostBinding,
                               now: TimeInterval) throws -> NativeTargetAcknowledgement {
        lock.lock()
        defer { lock.unlock() }
        try requireSimulation()
        try validateClock(now)
        guard host == hostBinding, observation.host == hostBinding else {
            throw NativeTargetAdapterError.hostMismatch
        }
        guard Self.valid(targetState), targetState.featureEnabled == true,
              let percent = targetState.targetPercent,
              Self.supportedTargetRange.contains(percent) else {
            throw NativeTargetAdapterError.invalidTarget
        }
        try validateObservation(observation, expectedState: expectedCurrentState, now: now)
        guard registration != .unknown else { throw NativeTargetAdapterError.stateMismatch }
        if fault == .rejectRegistration { throw NativeTargetAdapterError.registrationRejected }

        sequence += 1
        if fault == .registrationReadbackMismatch {
            registration = .unknown
        } else {
            currentState = targetState
            registration = .registered
        }
        lastReadback = nil
        return .init(operation: .registerTarget, requestedState: targetState,
                     acknowledgedAt: now, sequence: sequence,
                     backendID: descriptor.identifier, backendRevision: descriptor.revision, source: .mock)
    }

    public func restoreOriginalTarget(_ originalState: NativeLimitPreferenceState,
                                      expectedCurrentState: NativeLimitPreferenceState,
                                      basedOn observation: NativeTargetReadback,
                                      host: NativeHostBinding,
                                      now: TimeInterval) throws -> NativeTargetAcknowledgement {
        lock.lock()
        defer { lock.unlock() }
        try requireSimulation()
        try validateClock(now)
        guard host == hostBinding, observation.host == hostBinding else {
            throw NativeTargetAdapterError.hostMismatch
        }
        guard Self.valid(originalState), Self.valid(expectedCurrentState) else {
            throw NativeTargetAdapterError.invalidTarget
        }
        try validateObservation(observation, expectedState: expectedCurrentState, now: now)
        guard registration == .registered else { throw NativeTargetAdapterError.stateMismatch }
        if fault == .rejectRestore { throw NativeTargetAdapterError.restoreRejected }

        sequence += 1
        if fault == .restoreReadbackMismatch {
            registration = .unknown
        } else {
            currentState = originalState
            registration = Self.registrationState(for: originalState)
        }
        lastReadback = nil
        return .init(operation: .restoreOriginalTarget, requestedState: originalState,
                     acknowledgedAt: now, sequence: sequence,
                     backendID: descriptor.identifier, backendRevision: descriptor.revision, source: .mock)
    }

    private func requireSimulation() throws {
        guard simulationAllowed else { throw NativeTargetAdapterError.simulationRequired }
    }

    private func validateClock(_ now: TimeInterval) throws {
        guard now.isFinite, now >= 0, lastNow.map({ now > $0 }) ?? true else {
            throw NativeTargetAdapterError.invalidClock
        }
        lastNow = now
    }

    private func validateObservation(_ observation: NativeTargetReadback,
                                     expectedState: NativeLimitPreferenceState,
                                     now: TimeInterval) throws {
        guard observation.source == .mock,
              observation.backendID == descriptor.identifier,
              observation.backendRevision == descriptor.revision,
              observation.sequence == sequence,
              observation == lastReadback else {
            throw NativeTargetAdapterError.staleObservation
        }
        guard observation.acquiredAt.isFinite, observation.acquiredAt >= 0,
              now > observation.acquiredAt,
              now - observation.acquiredAt < Self.observationWindow else {
            throw NativeTargetAdapterError.staleObservation
        }
        guard observation.preferenceState == expectedState,
              currentState == expectedState,
              observation.registration == registration else {
            throw NativeTargetAdapterError.stateMismatch
        }
    }

    private static func valid(_ state: NativeLimitPreferenceState) -> Bool {
        (state.targetPercent.map { (1...100).contains($0) } ?? true) &&
            (state.featureEnabled != true || state.targetPercent != nil)
    }

    private static func registrationState(for state: NativeLimitPreferenceState)
        -> NativeTargetRegistrationState {
        state.featureEnabled == true ? .registered : .notRegistered
    }

    // Test-only injection models a user/OS change between two observations.
    func injectExternalStateForTesting(_ state: NativeLimitPreferenceState,
                                       registration: NativeTargetRegistrationState) {
        lock.lock()
        defer { lock.unlock() }
        currentState = state
        self.registration = registration
        sequence += 1
        lastReadback = nil
    }
}

public enum NativeTargetOSArchitectureGate: String, Encodable, Equatable, Sendable {
    case candidate
    case blocked
    case unknown
}

public enum NativeTargetFirmwareGate: String, Encodable, Equatable, Sendable {
    case unreviewed
}

public struct NativeTargetCompatibilityReport: Encodable, Sendable {
    public let host: NativeHostBinding
    public let osArchitectureGate: NativeTargetOSArchitectureGate
    public let firmwareGate: NativeTargetFirmwareGate
    public let modelFamilyVerified = false
    public let physicalMachineVerified = false
    public let productionAdapterAvailable = false
    public let executionAuthorized = false
}

private struct NativeTargetVersion {
    let values: [Int]

    init?(_ value: String) {
        guard value.utf8.count <= 32 else { return nil }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts.allSatisfy({ $0 == "0" || !$0.hasPrefix("0") }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]),
              major > 0, minor >= 0, patch >= 0 else { return nil }
        values = [major, minor, patch]
    }

    var meetsNativeChargeLimitOSGate: Bool {
        values[0] > 26 || (values[0] == 26 && (values[1] > 4 || (values[1] == 4 && values[2] >= 0)))
    }
}

public enum NativeTargetCompatibility {
    public static func evaluate(host: NativeHostBinding) -> NativeTargetCompatibilityReport {
        let version = NativeTargetVersion(host.osVersion)
        let gate: NativeTargetOSArchitectureGate
        if version == nil {
            gate = .unknown
        } else if host.architecture != .arm64 || version?.meetsNativeChargeLimitOSGate != true {
            gate = .blocked
        } else {
            gate = .candidate
        }
        return .init(host: host, osArchitectureGate: gate, firmwareGate: .unreviewed)
    }
}
#endif

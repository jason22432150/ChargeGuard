import Foundation

public enum ThermalSettingsError: Error, Equatable {
    case invalidThreshold, invalidHysteresis, invalidCooldown
}

public struct ThermalSettings: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let maximumCelsius: Int
    public let hysteresisCelsius: Int
    public let cooldownSeconds: Int
    public var recoveryCelsius: Int { maximumCelsius - hysteresisCelsius }

    public init(enabled: Bool = false, maximumCelsius: Int = 40,
                hysteresisCelsius: Int = 3, cooldownSeconds: Int = 120) throws {
        guard (30...50).contains(maximumCelsius) else { throw ThermalSettingsError.invalidThreshold }
        guard (2...10).contains(hysteresisCelsius) else { throw ThermalSettingsError.invalidHysteresis }
        guard (30...600).contains(cooldownSeconds) else { throw ThermalSettingsError.invalidCooldown }
        self.enabled = enabled
        self.maximumCelsius = maximumCelsius
        self.hysteresisCelsius = hysteresisCelsius
        self.cooldownSeconds = cooldownSeconds
    }

    public static func defaults() -> Self {
        do { return try .init() }
        catch { preconditionFailure("Invalid built-in thermal defaults") }
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, maximumCelsius, hysteresisCelsius, cooldownSeconds
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        do {
            try self.init(enabled: values.decode(Bool.self, forKey: .enabled),
                          maximumCelsius: values.decode(Int.self, forKey: .maximumCelsius),
                          hysteresisCelsius: values.decode(Int.self, forKey: .hysteresisCelsius),
                          cooldownSeconds: values.decode(Int.self, forKey: .cooldownSeconds))
        } catch {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid thermal settings", underlyingError: error))
        }
    }
}

// Explicit simulation input. Never take temperature from unverified IORegistry details.
public struct ThermalSample: Sendable {
    public let celsius: Double
    public let acquiredAt: TimeInterval
    public init(celsius: Double, acquiredAt: TimeInterval) {
        self.celsius = celsius
        self.acquiredAt = acquiredAt
    }
}

public enum ThermalStatus: String, Encodable, Sendable {
    case disabled, normal, overheated, cooling, unavailable
}

public enum ThermalWarning: String, Encodable, Sendable {
    case chargingOverheat, dischargingOverheat, overheat, temperatureUnavailable
}

public struct ThermalAssessment: Encodable, Equatable, Sendable {
    public let status: ThermalStatus
    public let warning: ThermalWarning?
    public var inhibitRequired: Bool {
        status == .overheated || status == .cooling || status == .unavailable
    }
    internal init(_ status: ThermalStatus, warning: ThermalWarning? = nil) {
        self.status = status
        self.warning = warning
    }
    private enum CodingKeys: String, CodingKey { case status, warning, inhibitRequired }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(status, forKey: .status)
        try values.encodeIfPresent(warning, forKey: .warning)
        try values.encode(inhibitRequired, forKey: .inhibitRequired)
    }
}

public struct ThermalMemory: Encodable, Equatable, Sendable {
    public let settings: ThermalSettings?
    public let holding: Bool
    public let coolingSince: TimeInterval?
    public let lastAcquiredAt: TimeInterval?
    public let lastCelsius: Double?
    public init() {
        settings = nil
        holding = false
        coolingSince = nil
        lastAcquiredAt = nil
        lastCelsius = nil
    }
    fileprivate init(settings: ThermalSettings, holding: Bool, coolingSince: TimeInterval?,
                     sample: ThermalSample?) {
        self.settings = settings
        self.holding = holding
        self.coolingSince = coolingSince
        lastAcquiredAt = sample?.acquiredAt
        lastCelsius = sample?.celsius
    }
}

public enum ThermalPolicy {
    // Pure, explicit clock; maximum age/gap are simulation policy, not hardware qualification.
    public static let maxSampleAge: TimeInterval = 60
    public static let maxSampleGap: TimeInterval = 60

    public static func evaluate(_ input: PolicyInput, memory: ThermalMemory = .init())
        -> (assessment: ThermalAssessment, memory: ThermalMemory) {
        let settings = input.settings.thermal
        guard input.settings.enabled, settings.enabled else { return (.init(.disabled), .init()) }
        if let snapshot = input.snapshot, snapshot.source != .mock {
            return (.init(.unavailable), .init())
        }
        // Changing thresholds while a hold exists cannot silently clear the hold.
        let previousHold = memory.holding
        let sameSettings = memory.settings == settings
        func invalid() -> (ThermalAssessment, ThermalMemory) {
            (.init(.unavailable, warning: .temperatureUnavailable),
             .init(settings: settings, holding: true, coolingSince: nil, sample: nil))
        }
        guard !input.sleeping, input.freshness == .fresh,
              let snapshot = input.snapshot, snapshot.source == .mock, snapshot.presence == .present,
              let sample = input.thermalSample, let now = input.monotonicNow,
              sample.celsius.isFinite, (0...90).contains(sample.celsius),
              sample.acquiredAt.isFinite, sample.acquiredAt >= 0, now.isFinite,
              now >= sample.acquiredAt, now - sample.acquiredAt <= maxSampleAge else { return invalid() }

        if let last = memory.lastAcquiredAt {
            guard sample.acquiredAt >= last else { return invalid() }
            if sample.acquiredAt == last && sample.celsius != memory.lastCelsius { return invalid() }
        }

        func result(_ status: ThermalStatus, holding: Bool, since: TimeInterval? = nil,
                    warning: ThermalWarning? = nil) -> (ThermalAssessment, ThermalMemory) {
            (.init(status, warning: warning),
             .init(settings: settings, holding: holding, coolingSince: since, sample: sample))
        }
        if sample.celsius >= Double(settings.maximumCelsius) {
            let warning: ThermalWarning = snapshot.isCharging == true ? .chargingOverheat
                : snapshot.powerSource == .battery && snapshot.isCharging == false ? .dischargingOverheat : .overheat
            return result(.overheated, holding: true, warning: warning)
        }
        guard previousHold else { return result(.normal, holding: false) }
        guard sample.celsius <= Double(settings.recoveryCelsius) else {
            return result(.cooling, holding: true)
        }
        // Count elapsed time between distinct observations, not caller time.
        // A missing, out-of-order, or widely separated sample resets the dwell.
        let contiguous = sameSettings && memory.lastAcquiredAt.map {
            sample.acquiredAt - $0 <= maxSampleGap
        } == true
        let since = contiguous ? (memory.coolingSince ?? sample.acquiredAt) : sample.acquiredAt
        if sample.acquiredAt - since >= Double(settings.cooldownSeconds) {
            return result(.normal, holding: false)
        }
        return result(.cooling, holding: true, since: since)
    }
}

import Foundation

public enum PolicySettingsError: Error, Equatable {
    case lowerOutOfRange
    case upperOutOfRange
    case unorderedLimits
}

// Candidate product ranges, not hardware capability evidence.
public struct ChargeLimits: Codable, Equatable, Sendable {
    public let lower: Int
    public let upper: Int

    public init(lower: Int, upper: Int) throws {
        guard (10...90).contains(lower) else { throw PolicySettingsError.lowerOutOfRange }
        guard (15...100).contains(upper) else { throw PolicySettingsError.upperOutOfRange }
        guard lower < upper else { throw PolicySettingsError.unorderedLimits }
        self.lower = lower
        self.upper = upper
    }

    private enum CodingKeys: String, CodingKey { case lower, upper }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let lower = try values.decode(Int.self, forKey: .lower)
        let upper = try values.decode(Int.self, forKey: .upper)
        do {
            try self.init(lower: lower, upper: upper)
        } catch {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid charge limits", underlyingError: error))
        }
    }
}

public enum AboveLimitMode: String, Codable, Sendable {
    case maintain, discharge
}

public enum SleepChargingMode: String, Codable, Sendable {
    case maintain, inhibitCharging
}

public struct PolicySettings: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let limits: ChargeLimits
    public let aboveLimitMode: AboveLimitMode
    public let sleepChargingMode: SleepChargingMode

    public init(enabled: Bool = false, limits: ChargeLimits,
                aboveLimitMode: AboveLimitMode = .maintain,
                sleepChargingMode: SleepChargingMode = .maintain) {
        self.enabled = enabled
        self.limits = limits
        self.aboveLimitMode = aboveLimitMode
        self.sleepChargingMode = sleepChargingMode
    }

    public static func defaults() -> Self {
        // Built-in constants are covered by tests.
        .init(limits: ChargeLimits.defaults())
    }
}

extension ChargeLimits {
    static func defaults() -> Self {
        // Compile-time constants; keep the validated initializer as the sole path.
        do { return try .init(lower: 25, upper: 80) }
        catch { preconditionFailure("Invalid built-in policy defaults") }
    }
}

import Foundation

// Deliberately distinct from the helper's persisted PolicySettings.
// The switch enables only the isolated simulator, never physical control.
public struct PolicyPreviewPreferences: Codable, Equatable, Sendable {
    public var previewEnabled = false
    public var lower = 25
    public var upper = 80
    public var dischargeAboveLimit = false
    public var inhibitBeforeSleep = false
    public var thermalEnabled = false
    public var maximumCelsius = 40
    public var hysteresisCelsius = 3
    public var cooldownSeconds = 120

    public init() {}

    public func validatedSettings() throws -> PolicySettings {
        let limits = try ChargeLimits(lower: lower, upper: upper)
        let thermal = try ThermalSettings(enabled: thermalEnabled, maximumCelsius: maximumCelsius,
            hysteresisCelsius: hysteresisCelsius, cooldownSeconds: cooldownSeconds)
        return .init(enabled: previewEnabled, limits: limits,
            aboveLimitMode: dischargeAboveLimit ? .discharge : .maintain,
            sleepChargingMode: inhibitBeforeSleep ? .inhibitCharging : .maintain, thermal: thermal)
    }
}

public enum PolicyPreviewLoadState: Equatable, Sendable { case defaults, loaded, needsReset }
public struct PolicyPreviewLoadResult: Equatable, Sendable {
    public let preferences: PolicyPreviewPreferences
    public let state: PolicyPreviewLoadState
}
public enum PolicyPreviewError: Error, Equatable, Sendable {
    case needsReset, invalidEncoding, simulationRequired, invalidFixture
}
public final class PolicyPreviewStore {
    public static let key = "ChargeGuard.policyPreview.v1"
    public static let maximumBytes = 4096
    private struct Record: Codable {
        let schemaVersion: Int
        let preferences: PolicyPreviewPreferences
    }
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private func encode(_ p: PolicyPreviewPreferences) throws -> Data {
        _ = try p.validatedSettings()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Record(schemaVersion: 1, preferences: p))
        guard data.count <= Self.maximumBytes else { throw PolicyPreviewError.invalidEncoding }
        return data
    }
    public func load() -> PolicyPreviewLoadResult {
        guard let raw = defaults.object(forKey: Self.key) else {
            return .init(preferences: .init(), state: .defaults)
        }
        guard let data = raw as? Data, data.count <= Self.maximumBytes,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.schemaVersion == 1,
              let canonical = try? encode(record.preferences), canonical == data else {
            return .init(preferences: .init(), state: .needsReset)
        }
        return .init(preferences: record.preferences, state: .loaded)
    }
    public func save(_ value: PolicyPreviewPreferences) throws {
        guard load().state != .needsReset else { throw PolicyPreviewError.needsReset }
        defaults.set(try encode(value), forKey: Self.key)
    }
    @discardableResult
    public func reset() throws -> PolicyPreviewPreferences {
        let value = PolicyPreviewPreferences()
        defaults.set(try encode(value), forKey: Self.key)
        return value
    }
}

public enum PolicyPreviewPower: String, CaseIterable, Hashable, Sendable {
    case charging, adapterHolding, disconnected
}
public enum PolicyPreviewMoment: String, CaseIterable, Hashable, Sendable {
    case awake, preparingSleep
}
public struct PolicyPreviewFixture: Equatable, Sendable {
    public var percent = 60
    public var power: PolicyPreviewPower = .charging
    public var temperatureCelsius: Int? = 35
    public var moment: PolicyPreviewMoment = .awake
    public init() {}
}
public struct PolicyPreviewResult: Encodable, Sendable {
    public let intent: PolicyIntent
    public let reason: String
    public let thermalInhibitRequired: Bool
    public let simulated = true
    public let executionAuthorized = false
    public let physicalControlAvailable = false
}

// Pure single-observation fixture. No caller-supplied BatterySnapshot,
// hardware reader, live time, ownership, journal or transaction path.
public enum PolicyPreviewEvaluator {
    public static func evaluate(_ preferences: PolicyPreviewPreferences,
                                fixture: PolicyPreviewFixture,
                                simulationAllowed: Bool = false) throws -> PolicyPreviewResult {
        guard simulationAllowed else { throw PolicyPreviewError.simulationRequired }
        let settings = try preferences.validatedSettings()
        guard (0...100).contains(fixture.percent),
              fixture.temperatureCelsius.map({ (0...90).contains($0) }) ?? true
              else { throw PolicyPreviewError.invalidFixture }
        let disconnected = fixture.power == .disconnected
        let snapshot = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: 0), source: .mock,
            presence: .present, powerSource: disconnected ? .battery : .adapter,
            chargePercent: Double(fixture.percent), isCharging: fixture.power == .charging,
            adapterConnection: disconnected ? .disconnected : .connected)
        let input = PolicyInput(settings: settings, freshness: .fresh, snapshot: snapshot,
            thermalSample: fixture.temperatureCelsius.map { .init(celsius: Double($0), acquiredAt: 0) },
            monotonicNow: 0)
        switch fixture.moment {
        case .awake:
            let d = PolicyEngine.evaluate(input)
            return .init(intent: d.intent, reason: d.reason.rawValue,
                         thermalInhibitRequired: d.thermal.inhibitRequired)
        case .preparingSleep:
            let d = SleepPolicy.advance(.prepare, sample: .init(input: input, generation: 0, acquiredAt: 0), now: 0)
            return .init(intent: d.intent, reason: d.reason.rawValue, thermalInhibitRequired: d.thermalInhibitRequired)
        }
    }
}

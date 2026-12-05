import Foundation

// UI-only LED preference, independent of charging policy and hardware state.
public struct MagSafePreviewPreferences: Codable, Equatable, Sendable {
    public var greenAtOrAboveLimit = false
    public init() {}
}
public enum MagSafePreviewLoadState: Equatable, Sendable { case defaults, loaded, needsReset }
public struct MagSafePreviewLoadResult: Equatable, Sendable {
    public let preferences: MagSafePreviewPreferences
    public let state: MagSafePreviewLoadState
}
public enum MagSafePreferenceError: Error, Equatable, Sendable {
    case needsReset, invalidEncoding, simulationRequired, invalidFixture
}
public final class MagSafePreviewStore {
    public static let key = "ChargeGuard.magSafePreview.v1"
    public static let maximumBytes = 4096
    private struct Record: Codable {
        let schemaVersion: Int
        let preferences: MagSafePreviewPreferences
    }
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private func encode(_ p: MagSafePreviewPreferences) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Record(schemaVersion: 1, preferences: p))
        guard data.count <= Self.maximumBytes else { throw MagSafePreferenceError.invalidEncoding }
        return data
    }
    public func load() -> MagSafePreviewLoadResult {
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
    public func save(_ p: MagSafePreviewPreferences) throws {
        guard load().state != .needsReset else { throw MagSafePreferenceError.needsReset }
        defaults.set(try encode(p), forKey: Self.key)
    }
    @discardableResult
    public func reset() throws -> MagSafePreviewPreferences {
        let p = MagSafePreviewPreferences()
        defaults.set(try encode(p), forKey: Self.key)
        return p
    }
}
public struct MagSafePreferenceFixture: Sendable {
    public var cable: MagSafeFixtureCable = .unknown
    public var percent = 80
    public var power: PolicyPreviewPower = .adapterHolding
    public var fresh = true
    public var sleeping = false
    public var reviewRequired = false
    public var thermalHold = false
    public init() {}
}

// Accept only explicit synthetic fields and a validated simulation profile.
// No hardware snapshots, connected-cable discovery, real clock or LED I/O.
// Neither a green preview nor systemManaged constitutes an applied write.
public enum MagSafePreferenceEvaluator {
    public static func evaluate(_ preference: MagSafePreviewPreferences,
                                policy: PolicyPreviewPreferences,
                                fixture: MagSafePreferenceFixture,
                                simulationAllowed: Bool = false) throws -> MagSafePreviewReport {
        guard simulationAllowed else { throw MagSafePreferenceError.simulationRequired }
        let settings = try policy.validatedSettings()
        guard (0...100).contains(fixture.percent) else { throw MagSafePreferenceError.invalidFixture }
        let disconnected = fixture.power == .disconnected || fixture.cable == .disconnected
        let snapshot = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: 0), source: .mock,
            presence: .present, powerSource: disconnected ? .battery : .adapter,
            chargePercent: Double(fixture.percent),
            isCharging: !disconnected && fixture.power == .charging,
            adapterConnection: disconnected ? .disconnected : .connected)
        return MagSafePreview.evaluate(snapshot: snapshot, freshness: fixture.fresh ? .fresh : .stale,
            settings: settings, mode: preference.greenAtOrAboveLimit ? .greenAtOrAboveLimit : .systemManaged,
            cable: fixture.cable, sleeping: fixture.sleeping, reviewRequired: fixture.reviewRequired,
            thermalHold: fixture.thermalHold, simulationAllowed: true)
    }
}

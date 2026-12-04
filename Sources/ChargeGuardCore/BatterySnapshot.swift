import Foundation

public enum BatteryPresence: String, Codable, Sendable {
    case present, absent, unknown
}
public enum PowerSource: String, Codable, Sendable {
    case adapter, battery, unknown
}
public enum AdapterConnection: String, Codable, Sendable {
    case connected, disconnected, unknown
}
public enum ReadingSource: String, Codable, Sendable {
    case ioPowerSources, mock, unsupported
}
public struct BatterySnapshot: Encodable, Equatable, Sendable {
    public let sampledAt: Date
    public let source: ReadingSource
    public let presence: BatteryPresence
    public let powerSource: PowerSource
    public let adapterConnection: AdapterConnection
    public let chargePercent: Double?
    public let isCharging: Bool?
    public let minutesToEmpty: Int?
    public let minutesToFull: Int?
    public let details: BatteryDetails?
    public let systemHealth: SystemBatteryHealth?

    public init(sampledAt: Date, source: ReadingSource, presence: BatteryPresence,
                powerSource: PowerSource = .unknown, chargePercent: Double? = nil,
                isCharging: Bool? = nil, minutesToEmpty: Int? = nil, minutesToFull: Int? = nil,
                details: BatteryDetails? = nil, systemHealth: SystemBatteryHealth? = nil,
                adapterConnection: AdapterConnection = .unknown) {
        self.systemHealth = presence == .present ? systemHealth : nil
        self.details = presence == .present ? details : nil
        self.sampledAt = sampledAt
        self.source = source
        self.presence = presence
        self.adapterConnection = presence == .present ? adapterConnection : .unknown
        self.powerSource = presence == .present ? powerSource : .unknown
        self.chargePercent = presence == .present ? chargePercent.flatMap {
            $0.isFinite && (0...100).contains($0) ? $0 : nil
        } : nil
        self.isCharging = presence == .present ? isCharging : nil
        self.minutesToEmpty = presence == .present && powerSource == .battery && isCharging != true
            ? minutesToEmpty.flatMap { $0 >= 0 ? $0 : nil } : nil
        self.minutesToFull = presence == .present && powerSource == .adapter && isCharging == true
            ? minutesToFull.flatMap { $0 >= 0 ? $0 : nil } : nil
    }

    public static func percentage(current: Int?, maximum: Int?) -> Double? {
        guard let current, let maximum, maximum > 0,
              current >= 0, current <= maximum else { return nil }
        return Double(current) / Double(maximum) * 100
    }
}

public protocol BatteryReading {
    func snapshot() -> BatterySnapshot
}

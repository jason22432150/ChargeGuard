import Foundation

public struct BatteryMetric: Encodable, Equatable, Sendable {
    public let value: Double
    public let unit: String
    public let source: String
    public init(value: Double, unit: String, source: String) {
        self.value = value
        self.unit = unit
        self.source = source
    }
}

// IORegistry layouts/units are observational; these values are diagnostic
// candidates, not qualified inputs for a charge or thermal controller.
public struct BatteryDetails: Encodable, Equatable, Sendable {
    public let sampledAt: Date
    public let verification: String
    public let currentCapacity: BatteryMetric?
    public let designCapacity: BatteryMetric?
    public let fullChargeCapacity: BatteryMetric?
    public let nominalCapacity: BatteryMetric?
    public let estimatedCapacityHealth: BatteryMetric?
    public let cycleCount: BatteryMetric?
    public let temperature: BatteryMetric?
    public let voltage: BatteryMetric?
    public let current: BatteryMetric?
    public let estimatedBatteryPower: BatteryMetric?

    public init(sampledAt: Date, currentCapacity: BatteryMetric? = nil,
                designCapacity: BatteryMetric? = nil, fullChargeCapacity: BatteryMetric? = nil,
                nominalCapacity: BatteryMetric? = nil, estimatedCapacityHealth: BatteryMetric? = nil,
                cycleCount: BatteryMetric? = nil, temperature: BatteryMetric? = nil,
                voltage: BatteryMetric? = nil, current: BatteryMetric? = nil,
                estimatedBatteryPower: BatteryMetric? = nil) {
        self.sampledAt = sampledAt
        self.verification = "diagnostic-unverified"
        self.currentCapacity = currentCapacity
        self.designCapacity = designCapacity
        self.fullChargeCapacity = fullChargeCapacity
        self.nominalCapacity = nominalCapacity
        self.estimatedCapacityHealth = estimatedCapacityHealth
        self.cycleCount = cycleCount
        self.temperature = temperature
        self.voltage = voltage
        self.current = current
        self.estimatedBatteryPower = estimatedBatteryPower
    }
}

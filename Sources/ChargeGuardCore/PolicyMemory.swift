import Foundation

public enum ChargeLatch: String, Encodable, Sendable {
    case charging, holding, discharging, restoringAdapter
}

// Deliberately not Decodable: restart begins empty rather than trusting
// previously serialized policy state. A latch is a desired simulation state.
public struct PolicyMemory: Encodable, Equatable, Sendable {
    public let settings: PolicySettings?
    public let latch: ChargeLatch?
    public let thermal: ThermalMemory

    public init() {
        settings = nil
        latch = nil
        thermal = .init()
    }

    internal init(settings: PolicySettings?, latch: ChargeLatch?, thermal: ThermalMemory = .init()) {
        self.settings = settings
        self.latch = latch
        self.thermal = thermal
    }
    internal func withThermal(_ value: ThermalMemory) -> Self {
        .init(settings: settings, latch: latch, thermal: value)
    }
}

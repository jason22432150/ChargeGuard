import Foundation

public enum ChargeLatch: String, Encodable, Sendable {
    case charging, holding, discharging, restoringAdapter
}

// Deliberately not Decodable: restart begins empty rather than trusting
// previously serialized policy state. A latch is a desired simulation state.
public struct PolicyMemory: Encodable, Equatable, Sendable {
    public let settings: PolicySettings?
    public let latch: ChargeLatch?

    public init() {
        settings = nil
        latch = nil
    }

    internal init(settings: PolicySettings, latch: ChargeLatch) {
        self.settings = settings
        self.latch = latch
    }
}

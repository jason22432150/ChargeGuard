import Foundation

public enum LowBatteryLevel: String, Encodable, Sendable {
    case unavailable, normal, low, critical
}

public struct LowBatteryAssessment: Encodable, Equatable, Sendable {
    public let level: LowBatteryLevel
    public let forceDischargeProhibited: Bool
    public let thermalConflict: Bool

    internal init(level: LowBatteryLevel, thermalConflict: Bool = false) {
        self.level = level
        forceDischargeProhibited = level != .normal
        self.thermalConflict = thermalConflict
    }
}

public enum LowBatteryPolicy {
    // Simulation defaults, not firmware safety thresholds.
    public static let lowPercent: Double = 20
    public static let criticalPercent: Double = 10

    public static func assess(_ input: PolicyInput, thermal: ThermalAssessment)
        -> LowBatteryAssessment {
        guard !input.sleeping, input.freshness == .fresh,
              let snapshot = input.snapshot, snapshot.source != .unsupported,
              snapshot.presence == .present, let soc = snapshot.chargePercent,
              soc.isFinite, (0...100).contains(soc) else { return .init(level: .unavailable) }
        let level: LowBatteryLevel = soc <= criticalPercent ? .critical : soc <= lowPercent ? .low : .normal
        return .init(level: level, thermalConflict: level != .normal && thermal.inhibitRequired)
    }
}

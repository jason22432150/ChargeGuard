import Foundation

public enum MagSafeFixtureCable: String, Encodable, Hashable, Sendable {
    case original, magSafe2, magSafe3, usbC, disconnected, unknown
}
public enum MagSafePreviewMode: String, Encodable, Sendable {
    case systemManaged, greenAtOrAboveLimit
}
public enum MagSafePreviewReason: String, Encodable, Sendable {
    case previewDisabled, simulationRequired, foreignSource, unsafeOrUnknownState
    case cableUnsupported, protectionActive, belowLimit, charging, greenRequested
}
public enum MagSafeDesiredLED: String, Encodable, Sendable {
    case systemManaged, green
}
public struct MagSafePreviewReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let cable: MagSafeFixtureCable
    public let desiredLED: MagSafeDesiredLED
    public let reason: MagSafePreviewReason
    public let simulated = true
    public let observedLED: String? = nil
    public let nativeWritePerformed = false
    public let executionAuthorized = false
}

// Pure display preference only, not a backend command, firmware status,
// verified charging state or an actual restoration. No LED I/O or timers.
public enum MagSafePreview {
    public static func evaluate(snapshot: BatterySnapshot, freshness: Freshness,
                                settings: PolicySettings, mode: MagSafePreviewMode = .systemManaged,
                                cable: MagSafeFixtureCable = .unknown,
                                sleeping: Bool = false, reviewRequired: Bool = false,
                                thermalHold: Bool = false, simulationAllowed: Bool = false) -> MagSafePreviewReport {
        func result(_ reason: MagSafePreviewReason, led: MagSafeDesiredLED = .systemManaged) -> MagSafePreviewReport {
            .init(cable: cable, desiredLED: led, reason: reason)
        }
        guard simulationAllowed else { return result(.simulationRequired) }
        guard snapshot.source == .mock else { return result(.foreignSource) }
        guard settings.enabled, mode == .greenAtOrAboveLimit else { return result(.previewDisabled) }
        guard !sleeping, !reviewRequired, freshness == .fresh,
              snapshot.presence == .present, snapshot.adapterConnection == .connected,
              snapshot.powerSource == .adapter, let charging = snapshot.isCharging,
              let soc = snapshot.chargePercent, soc.isFinite, (0...100).contains(soc)
              else { return result(.unsafeOrUnknownState) }
        // No original MagSafe fixture is qualified in this task.
        guard cable == .magSafe2 || cable == .magSafe3 else { return result(.cableUnsupported) }
        // Thermal-enabled settings cannot establish a trusted clear state from
        // a Boolean fixture alone. Leave firmware indications unchanged.
        guard !thermalHold, !settings.thermal.enabled else { return result(.protectionActive) }
        guard soc >= Double(settings.limits.upper) else { return result(.belowLimit) }
        guard !charging else { return result(.charging) }
        return result(.greenRequested, led: .green)
    }
}

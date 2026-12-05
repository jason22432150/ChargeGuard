import Foundation

public enum ThermalEvidenceSource: String, Encodable, Sendable {
    case registryCandidate, explicitSimulation, unavailable
}
public enum ThermalEvidenceStatus: String, Encodable, Sendable {
    case diagnosticOnly, simulationOnly, missing, invalidValue, invalidProvenance, invalidClock
}
public struct ThermalEvidence: Encodable, Sendable {
    public let source: ThermalEvidenceSource
    public let status: ThermalEvidenceStatus
    public let candidateCelsius: Double?
    public let sensor: String?
    // Wall-clock observation time is diagnostic, not sensor acquisition time.
    public let observedAt: Date?
    public let simulatedAcquiredAt: TimeInterval?
    public let physicallyVerified = false
    public let usableForPhysicalPolicy = false
    public let executionAuthorized = false

    // Only the explicit simulation path can create a policy sample.
    // Revalidate against the caller's simulation clock at consumption.
    public func simulationSample(now: TimeInterval, simulationAllowed: Bool = false) -> ThermalSample? {
        guard simulationAllowed, source == .explicitSimulation, status == .simulationOnly,
              let value = candidateCelsius, let at = simulatedAcquiredAt,
              now.isFinite, now >= at, now - at <= ThermalPolicy.maxSampleAge else { return nil }
        return .init(celsius: value, acquiredAt: at)
    }
}
public enum ThermalEvidenceEvaluator {
    private static let registryPaths: Set<String> = [
        "AppleSmartBattery.Temperature",
        "AppleSmartBattery.BatteryData.Temperature",
        "AppleSmartBatteryPack.BatteryData.Temperature"
    ]
    public static func registry(snapshot: BatterySnapshot) -> ThermalEvidence {
        func result(_ status: ThermalEvidenceStatus, value: Double? = nil,
                    sensor: String? = nil, date: Date? = nil) -> ThermalEvidence {
            .init(source: .registryCandidate, status: status, candidateCelsius: value,
                  sensor: sensor, observedAt: date, simulatedAcquiredAt: nil)
        }
        guard snapshot.source == .ioPowerSources else { return result(.invalidProvenance) }
        guard snapshot.presence == .present, let details = snapshot.details,
              let metric = details.temperature else { return result(.missing) }
        guard details.verification == "diagnostic-unverified", metric.unit == "C",
              registryPaths.contains(metric.source) else { return result(.invalidProvenance) }
        guard metric.value.isFinite, metric.value > 0, metric.value <= 90 else {
            return result(.invalidValue)
        }
        guard details.sampledAt.timeIntervalSince1970.isFinite,
              snapshot.sampledAt.timeIntervalSince1970.isFinite,
              details.sampledAt >= snapshot.sampledAt else { return result(.invalidClock) }
        return result(.diagnosticOnly, value: metric.value, sensor: metric.source,
                      date: details.sampledAt)
    }
    public static func simulation(_ sample: ThermalSample?, now: TimeInterval) -> ThermalEvidence {
        func result(_ status: ThermalEvidenceStatus, value: Double? = nil,
                    at: TimeInterval? = nil) -> ThermalEvidence {
            .init(source: .explicitSimulation, status: status, candidateCelsius: value,
                  sensor: nil, observedAt: nil, simulatedAcquiredAt: at)
        }
        guard let sample else { return result(.missing) }
        guard sample.celsius.isFinite, (0...90).contains(sample.celsius) else { return result(.invalidValue) }
        guard sample.acquiredAt.isFinite, sample.acquiredAt >= 0, now.isFinite,
              now >= sample.acquiredAt, now - sample.acquiredAt <= ThermalPolicy.maxSampleAge else {
            return result(.invalidClock)
        }
        return result(.simulationOnly, value: sample.celsius, at: sample.acquiredAt)
    }
}

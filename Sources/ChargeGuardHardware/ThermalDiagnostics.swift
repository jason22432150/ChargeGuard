import Foundation
import ChargeGuardCore
import ChargeGuardMonitoring

public struct ThermalDiagnosticReport: Encodable, Sendable {
    public let schemaVersion = 1
    public let simulated: Bool
    public let evidence: ThermalEvidence
    // SMC fixture values remain separate from explicit policy input.
    public let smc: SMCDiagnosticReport?
    public let physicalSensorVerified = false
    public let physicalPolicyAvailable = false
    public let executionAuthorized = false
}

public enum ThermalDiagnostics {
    public static func system() -> ThermalDiagnosticReport {
        system(reader: SystemBatteryReader())
    }
    internal static func system(reader: any BatteryReading) -> ThermalDiagnosticReport {
        .init(simulated: false, evidence: ThermalEvidenceEvaluator.registry(snapshot: reader.snapshot()),
              smc: nil)
    }
    public static func fixture() -> ThermalDiagnosticReport {
        .init(simulated: true, evidence: ThermalEvidenceEvaluator.simulation(
            .init(celsius: 36, acquiredAt: 0), now: 0), smc: SMCReadOnlyClient.fixture())
    }
}

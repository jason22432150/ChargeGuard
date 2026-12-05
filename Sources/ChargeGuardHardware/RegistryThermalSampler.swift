import Foundation
import ChargeGuardCore
import ChargeGuardMonitoring

// Synchronous read-only adapter. The caller drives polling and sleep/wake.
// A timeout rejects late results; it cannot interrupt a blocked OS read.
public final class RegistryThermalSampler {
    private let reader: any BatteryReading
    private let clock: () -> TimeInterval
    private let session: ThermalSamplingSession

    public convenience init() throws {
        try self.init(reader: SystemBatteryReader(), clock: { ProcessInfo.processInfo.systemUptime })
    }
    internal init(reader: any BatteryReading, clock: @escaping () -> TimeInterval) throws {
        self.reader = reader
        self.clock = clock
        session = try ThermalSamplingSession()
    }
    public func poll() throws -> ThermalSamplingReport {
        let now = clock()
        guard let ticket = try session.begin(now: now) else { return try session.tick(now: now) }
        let snapshot = reader.snapshot()
        let finished = clock()
        do {
            return try session.completeRegistry(ticket, snapshot: snapshot, now: finished)
        } catch ThermalSamplingError.invalidTicket {
            // In this serialized synchronous adapter the ticket can only have
            // expired during the read. Return unavailable without the value.
            return try session.tick(now: finished)
        }
    }
    public func sleep() throws -> ThermalSamplingReport { try session.sleep(now: clock()) }
    public func wake() throws -> ThermalSamplingReport { try session.wake(now: clock()) }
}

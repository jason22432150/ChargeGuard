import Foundation
import ChargeGuardCore

public enum MockHardwareFault: Equatable, Sendable {
    case none, rejectBeforeApply, acknowledgeWithoutApplying, loseAcknowledgementAfterApply, readbackUnavailable
    case initialReadbackUnavailable
}

// A deterministic control-state fixture, not a physical battery plant.
// SOC does not change with time; systemManaged does not imply actual charging.
// No IOKit calls, device writes, background workers or OS services.
public final class MockHardwareBackend: BatteryBackend {
    public let kind: HardwareBackendKind = .mock
    public static let maximumRequests = 256
    private let id = UUID()
    private var initial: BatterySnapshot
    private let evolvingDischarge: Bool
    private let correlatedChargingTelemetry: Bool
    private let simulationAllowed: Bool
    private let fault: MockHardwareFault
    private let handoverFault: MockHardwareFault
    private let allowChargingFault: MockHardwareFault
    private var appliedFault: MockHardwareFault = .none
    private var lastNow: TimeInterval?
    private var seen = Set<UUID>()
    private var permission: ChargingPermission = .systemManaged
    private var supply: AdapterSupplyMode = .systemManaged
    private var applied: UUID?
    private var revision = 0
    private var reviewRequired = false
    private var pending: (request: HardwareRequest, acknowledgement: HardwareAcknowledgement)?

    public init(snapshot: BatterySnapshot, simulationAllowed: Bool = false, fault: MockHardwareFault = .none,
                evolvingDischarge: Bool = false, handoverFault: MockHardwareFault = .none,
                correlatedChargingTelemetry: Bool = false,
                allowChargingFault: MockHardwareFault = .none) throws {
        guard snapshot.source == .mock else { throw HardwareError.invalidState }
        initial = snapshot
        self.simulationAllowed = simulationAllowed
        self.fault = fault
        self.evolvingDischarge = evolvingDischarge
        self.correlatedChargingTelemetry = correlatedChargingTelemetry
        self.handoverFault = handoverFault
        self.allowChargingFault = allowChargingFault
    }

    private func clock(_ now: TimeInterval) throws {
        guard now.isFinite, now >= 0, lastNow.map({ now >= $0 }) ?? true else {
            reviewRequired = true
            throw HardwareError.invalidClock
        }
        lastNow = now
        if let pending, now - pending.acknowledgement.acknowledgedAt >= 10 {
            reviewRequired = true
        }
    }

    public func execute(_ request: HardwareRequest, now: TimeInterval) throws -> HardwareAcknowledgement {
        try clock(now)
        guard simulationAllowed else { throw HardwareError.simulationRequired }
        guard !reviewRequired else { throw HardwareError.reviewRequired }
        guard !seen.contains(request.id) else { throw HardwareError.replayedRequest }
        guard pending == nil else { throw HardwareError.reviewRequired }
        guard seen.count < Self.maximumRequests else { throw HardwareError.capacityExceeded }
        seen.insert(request.id)
        guard initial.presence == .present, let soc = initial.chargePercent,
              initial.adapterConnection == .connected, initial.powerSource != .unknown,
              let charging = initial.isCharging,
              !(initial.powerSource == .battery && charging) else { throw HardwareError.invalidState }
        if request.inhibitCharging &&
            (request.command == .allowCharging || request.command == .forceDischarge || request.command == .restoreSystem) {
            throw HardwareError.invalidState
        }
        if request.command == .forceDischarge && soc <= 20 { throw HardwareError.invalidState }
        // Prevent charging while the fixture still owns forced battery supply.
        if supply == .forcedBattery && (request.command == .allowCharging || request.command == .inhibitCharging) {
            throw HardwareError.invalidState
        }

        func reply(_ status: HardwareAcknowledgementStatus) -> HardwareAcknowledgement {
            .init(requestID: request.id, backendID: id, command: request.command,
                  inhibitCharging: request.inhibitCharging, acknowledgedAt: now, status: status)
        }
        let fault: MockHardwareFault
        if request.command == .restoreSystem && handoverFault != .none {
            fault = handoverFault
        } else if request.command == .allowCharging && allowChargingFault != .none {
            fault = allowChargingFault
        } else { fault = self.fault }
        if fault == .rejectBeforeApply {
            reviewRequired = true
            return reply(.rejected)
        }
        if fault == .acknowledgeWithoutApplying {
            let ack = reply(.acknowledged)
            pending = (request, ack)
            return ack
        }

        switch request.command {
        case .allowCharging:
            permission = .allowed
        case .inhibitCharging:
            permission = .inhibited
        case .forceDischarge:
            permission = .inhibited
            supply = .forcedBattery
        case .restoreAdapter:
            supply = .systemManaged
            if request.inhibitCharging { permission = .inhibited }
        case .restoreSystem:
            supply = .systemManaged
            permission = .systemManaged
        }
        revision += 1
        applied = request.id
        appliedFault = fault
        if fault == .loseAcknowledgementAfterApply {
            reviewRequired = true
            return reply(.uncertain)
        }
        let ack = reply(.acknowledged)
        pending = (request, ack)
        return ack
    }

    // Explicit fixture input only. No automatic drain or battery writes.
    // A pending or unverified force command cannot advance the fixture.
    public func advanceDischargeFixture(chargePercent: Double, now: TimeInterval) throws {
        let previous = lastNow
        try clock(now)
        guard simulationAllowed, evolvingDischarge else { throw HardwareError.simulationRequired }
        guard !reviewRequired, pending == nil else { throw HardwareError.reviewRequired }
        guard supply == .forcedBattery, let soc = initial.chargePercent,
              chargePercent.isFinite, chargePercent >= 0, chargePercent <= soc,
              previous.map({ now > $0 }) ?? false else {
            reviewRequired = true
            throw HardwareError.invalidState
        }
        initial = .init(sampledAt: Date(timeIntervalSince1970: now), source: .mock,
                        presence: .present, powerSource: .battery, chargePercent: chargePercent,
                        isCharging: false, adapterConnection: .connected)
    }

    public func readback(now: TimeInterval) throws -> HardwareReadback {
        try clock(now)
        // Distinguish a preflight observation failure from loss of post-apply
        // readback. The latter must not prevent the initial policy sample.
        guard fault != .initialReadbackUnavailable,
              appliedFault != .readbackUnavailable else {
            reviewRequired = true
            throw HardwareError.readbackUnavailable
        }
        // The fixture reports the original telemetry separately from its
        // simulated control flags; it never fabricates a physical transition.
        // Opt-in discharge fixture synthesizes correlated telemetry from its
        // control state; this is NOT an independent physical sensor.
        let telemetry: BatterySnapshot
        if (evolvingDischarge || correlatedChargingTelemetry), applied != nil {
            telemetry = .init(sampledAt: Date(timeIntervalSince1970: now), source: .mock,
                presence: initial.presence, powerSource: supply == .forcedBattery ? .battery : .adapter,
                chargePercent: initial.chargePercent,
                isCharging: supply == .systemManaged && permission == .allowed && (initial.chargePercent ?? 100) < 100,
                adapterConnection: initial.adapterConnection)
        } else { telemetry = initial }
        let observed = HardwareReadback(backendID: id, kind: kind, acquiredAt: now, snapshot: telemetry,
                     chargingPermission: permission, supplyMode: supply,
                     appliedRequestID: applied, revision: revision)
        if let pending, now > pending.acknowledgement.acknowledgedAt {
            if HardwareReadbackVerifier.confirms(pending.request, acknowledgement: pending.acknowledgement,
                                                 readback: observed, now: now) {
                self.pending = nil
            } else {
                reviewRequired = true
            }
        }
        return observed
    }
}

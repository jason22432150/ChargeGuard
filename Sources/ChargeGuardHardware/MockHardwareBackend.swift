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
    private let initial: BatterySnapshot
    private let simulationAllowed: Bool
    private let fault: MockHardwareFault
    private var lastNow: TimeInterval?
    private var seen = Set<UUID>()
    private var permission: ChargingPermission = .systemManaged
    private var supply: AdapterSupplyMode = .systemManaged
    private var applied: UUID?
    private var revision = 0
    private var reviewRequired = false
    private var pending: (request: HardwareRequest, acknowledgement: HardwareAcknowledgement)?

    public init(snapshot: BatterySnapshot, simulationAllowed: Bool = false, fault: MockHardwareFault = .none) throws {
        guard snapshot.source == .mock else { throw HardwareError.invalidState }
        initial = snapshot
        self.simulationAllowed = simulationAllowed
        self.fault = fault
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
        if fault == .loseAcknowledgementAfterApply {
            reviewRequired = true
            return reply(.uncertain)
        }
        let ack = reply(.acknowledged)
        pending = (request, ack)
        return ack
    }

    public func readback(now: TimeInterval) throws -> HardwareReadback {
        try clock(now)
        // Distinguish a preflight observation failure from loss of post-apply
        // readback. The latter must not prevent the initial policy sample.
        guard fault != .initialReadbackUnavailable,
              !(fault == .readbackUnavailable && applied != nil) else {
            reviewRequired = true
            throw HardwareError.readbackUnavailable
        }
        // The fixture reports the original telemetry separately from its
        // simulated control flags; it never fabricates a physical transition.
        let observed = HardwareReadback(backendID: id, kind: kind, acquiredAt: now, snapshot: initial,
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

import Foundation
import ChargeGuardCore
import ChargeGuardIPC
import ChargeGuardMonitoring

// In-process service only. No listener, privileges, mutable control state,
// system reader, or hardware executor. Mode is chosen at construction by
// the host, never from incoming request data.
public struct HelperService: Sendable {
    public let mode: HelperMode
    private let anonymousXPC: Bool

    public init(mode: HelperMode = .statusOnly, anonymousXPC: Bool = false) {
        self.mode = mode
        self.anonymousXPC = anonymousXPC
    }

    public func handle(_ data: Data) -> IPCResponse {
        switch IPCRequestCodec.decode(data) {
        case let .rejection(error, id):
            return .failure(error, requestID: id)
        case let .request(request):
            return handle(request)
        }
    }

    public func handle(_ request: IPCRequest) -> IPCResponse {
        let id = request.requestID
        if request.command == .getStatus {
            return .status(HelperStatus(mode: mode, anonymousXPC: anonymousXPC), requestID: id)
        }
        guard mode == .simulation else { return .failure(.simulationDisabled, requestID: id) }
        switch request.command {
        case .getStatus:
            return .status(HelperStatus(mode: mode, anonymousXPC: anonymousXPC), requestID: id)
        case .getMockSnapshot:
            return .snapshot(MockBatteryReader(scenario: .holding).snapshot(), requestID: id)
        case .listScenarios:
            return .scenarios(IPCScenario.allCases, requestID: id)
        case .runScenario:
            guard let name = request.scenario,
                  let scenario = SimulationScenario(rawValue: name.rawValue) else {
                return .failure(.invalidArguments, requestID: id)
            }
            return .report(ScenarioRunner.run(scenario), requestID: id)
        }
    }

    public func reply(to data: Data) throws -> Data {
        let response = handle(data)
        do { return try response.encoded() }
        catch let error as IPCErrorCode {
            return try IPCResponse.failure(error, requestID: response.requestID).encoded()
        } catch {
            return try IPCResponse.failure(.internalError, requestID: response.requestID).encoded()
        }
    }
}

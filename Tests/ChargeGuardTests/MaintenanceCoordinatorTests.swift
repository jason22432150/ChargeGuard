import XCTest
import ChargeGuardHelperCore

final class MaintenanceCoordinatorTests: XCTestCase {
    let old = InstallationManifest(build: 1)
    let new = InstallationManifest(build: 2)

    func obs(_ time: Double, installed: InstallationManifest? = nil,
             registration: RegistrationStatus = .notRegistered,
             stopped: Bool = true, ownership: OwnershipStatus = .idle,
             checkpoint: Bool = false, os: Int = 15) -> MaintenanceObservation {
        .init(acquiredAt: time, registration: registration, installed: installed,
              serviceStopped: stopped, ownership: ownership, hasCheckpoint: checkpoint, macOSMajor: os)
    }
    func step(_ event: MaintenanceEvent, _ now: Double, _ memory: MaintenanceMemory = .init()) -> MaintenanceDecision {
        let d = MaintenanceCoordinator.advance(event, memory: memory, now: now, simulationAllowed: true)
        XCTAssertFalse(d.registrationAuthorized)
        XCTAssertFalse(d.executionAuthorized)
        XCTAssertFalse(d.filesystemMutationAuthorized)
        return d
    }
    func update() -> MaintenanceDecision {
        step(.request(.update, target: new, observation: obs(0, installed: old, registration: .enabled)), 0)
    }
    func testDefaultDenied() {
        let d = MaintenanceCoordinator.advance(.request(.install, target: new, observation: obs(0)), now: 0)
        XCTAssertEqual(d.reason, .simulationRequired)
        XCTAssertEqual(d.action, .none)
    }
    func testInstallNeedsAckAndNewObservation() {
        let start = step(.request(.install, target: old, observation: obs(0)), 0)
        XCTAssertEqual(start.action, .installMock)
        let pre = step(.observe(obs(1, installed: old, registration: .requiresApproval)), 1, start.nextMemory)
        XCTAssertEqual(pre.nextMemory.phase, .awaitingAcknowledgement)
        let ack = step(.acknowledge(.init(id: 1, kind: .install, succeeded: true)), 2, pre.nextMemory)
        let same = step(.observe(obs(2, installed: old, registration: .requiresApproval)), 2, ack.nextMemory)
        XCTAssertEqual(same.nextMemory.phase, .awaitingObservation)
        let done = step(.observe(obs(3, installed: old, registration: .requiresApproval)), 3, same.nextMemory)
        XCTAssertEqual(done.reason, .verified)
        XCTAssertEqual(done.nextMemory.phase, .completed)
        XCTAssertEqual(done.action, .none)
    }
    func testUnsafePreflightBlocksUpdateAndRemoval() {
        for observation in [
            obs(0, installed: old, registration: .enabled, stopped: false),
            obs(0, installed: old, registration: .enabled, ownership: .owned),
            obs(0, installed: old, registration: .enabled, ownership: .reviewRequired),
            obs(0, installed: old, registration: .enabled, checkpoint: true),
            obs(0, installed: old, registration: .unknown)
        ] {
            XCTAssertEqual(step(.request(.update, target: new, observation: observation), 0).reason, .unsafePreflight)
            XCTAssertEqual(step(.request(.remove, target: nil, observation: observation), 0).action, .none)
        }
    }
    func testVersionAndSchemaCompatibility() {
        let present = obs(0, installed: old, registration: .enabled)
        for manifest in [InstallationManifest(build: 2, protocolVersion: 2),
                         InstallationManifest(build: 2, settingsSchema: 2),
                         InstallationManifest(build: 2, minimumMacOSMajor: 16),
                         InstallationManifest(build: 0)] {
            XCTAssertEqual(step(.request(.update, target: manifest, observation: present), 0).reason, .incompatibleManifest)
        }
        XCTAssertEqual(step(.request(.update, target: old, observation: present), 0).reason, .invalidVersionTransition)
    }
    func testUpdateSuccessAndRemovalAreDistinctTransactions() {
        let start = update()
        XCTAssertEqual(start.action, .updateMock)
        let ack = step(.acknowledge(.init(id: 1, kind: .update, succeeded: true)), 1, start.nextMemory)
        let verified = step(.observe(obs(2, installed: new, registration: .enabled)), 2, ack.nextMemory)
        XCTAssertEqual(verified.reason, .verified)
        let remove = step(.request(.remove, target: nil, observation: obs(3, installed: new, registration: .enabled)), 3, verified.nextMemory)
        XCTAssertEqual(remove.transactionID, 2)
        XCTAssertEqual(remove.action, .removeMock)
        let stale = step(.acknowledge(.init(id: 1, kind: .update, succeeded: true)), 4, remove.nextMemory)
        XCTAssertEqual(stale.reason, .wrongFeedback)
        let confirmed = step(.acknowledge(.init(id: 2, kind: .remove, succeeded: true)), 5, stale.nextMemory)
        XCTAssertEqual(step(.observe(obs(6)), 6, confirmed.nextMemory).reason, .verified)
    }
    func testFailureOffersOnlyDiagnosticRollbackCandidate() {
        let d = update()
        let failure = step(.acknowledge(.init(id: 1, kind: .update, succeeded: false)), 1, d.nextMemory)
        XCTAssertEqual(failure.nextMemory.phase, .reviewRequired)
        XCTAssertEqual(failure.rollbackCandidate, old)
        XCTAssertEqual(failure.action, .none)
        XCTAssertEqual(step(.request(.update, target: new, observation: obs(2, installed: old, registration: .enabled)), 2, failure.nextMemory).reason, .reviewRequired)
    }
    func testTimeoutAndWrongObservation() {
        let d = update()
        XCTAssertEqual(step(.tick, 10, d.nextMemory).reason, .acknowledgementTimeout)
        let ack = step(.acknowledge(.init(id: 1, kind: .update, succeeded: true)), 1, d.nextMemory)
        XCTAssertEqual(step(.tick, 16, ack.nextMemory).reason, .observationTimeout)
        XCTAssertEqual(step(.observe(obs(2, installed: old, registration: .enabled)), 2, ack.nextMemory).reason, .observationMismatch)
    }
    func testOwnershipChangeDuringMaintenanceLatchesReview() {
        let d = update()
        let unsafe = step(.observe(obs(1, installed: old, registration: .enabled, ownership: .owned)), 1, d.nextMemory)
        XCTAssertEqual(unsafe.nextMemory.phase, .reviewRequired)
        XCTAssertEqual(unsafe.reason, .unsafePreflight)
        XCTAssertEqual(unsafe.action, .none)
    }
    func testStaleObservationAndClockRegression() {
        XCTAssertEqual(step(.request(.install, target: old, observation: obs(0)), 15).reason, .staleObservation)
        let d = update()
        XCTAssertEqual(step(.observe(obs(0, installed: old, registration: .enabled)), 1, d.nextMemory).reason, .staleObservation)
        XCTAssertEqual(step(.tick, -1, d.nextMemory).reason, .invalidClock)
    }
    func testDisablingSimulationMidTransactionRequiresReview() {
        let d = update()
        let off = MaintenanceCoordinator.advance(.tick, memory: d.nextMemory, now: 1)
        XCTAssertEqual(off.nextMemory.phase, .reviewRequired)
        XCTAssertEqual(off.action, .none)
    }
}

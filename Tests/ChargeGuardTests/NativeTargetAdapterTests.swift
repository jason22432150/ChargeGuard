#if os(macOS)
import Foundation
import XCTest
@testable import ChargeGuardHelperCore

final class NativeTargetAdapterTests: XCTestCase {
    private func host(_ version: String = "27.2.1",
                      architecture: NativeHostArchitecture = .arm64,
                      model: String = "Mac14,10",
                      firmware: String = "11881.140.96.0.0") throws -> NativeHostBinding {
        try XCTUnwrap(NativeHostBinding(model: model, architecture: architecture,
            osVersion: version, osBuild: "26B131", firmwareVersion: firmware))
    }

    private func state(_ enabled: Bool?, _ percent: Int?) throws -> NativeLimitPreferenceState {
        try XCTUnwrap(NativeLimitPreferenceState(featureEnabled: enabled, targetPercent: percent))
    }

    private func adapter(_ initial: NativeLimitPreferenceState,
                         fault: MockNativeTargetFault = .none) throws -> MockNativeTargetAdapter {
        MockNativeTargetAdapter(host: try host(), initialState: initial,
                                simulationAllowed: true, fault: fault)
    }

    func testProductionAdapterIsUnavailableAndCompatibilityIsOnlyCandidate() throws {
        let report = NativeTargetCompatibility.evaluate(host: try host())
        XCTAssertEqual(report.osArchitectureGate, .candidate)
        XCTAssertEqual(report.firmwareGate, .unreviewed)
        XCTAssertFalse(report.modelFamilyVerified)
        XCTAssertFalse(report.physicalMachineVerified)
        XCTAssertFalse(report.productionAdapterAvailable)
        XCTAssertFalse(report.executionAuthorized)

        let intel = NativeTargetCompatibility.evaluate(host: try host("27.2.1", architecture: .x86_64))
        XCTAssertEqual(intel.osArchitectureGate, .blocked)
        let oldOS = NativeTargetCompatibility.evaluate(host: try host("26.3.9"))
        XCTAssertEqual(oldOS.osArchitectureGate, .blocked)
        let invalid = NativeTargetCompatibility.evaluate(host: try host("27.invalid.1"))
        XCTAssertEqual(invalid.osArchitectureGate, .unknown)
    }

    func testDescriptorSeparatesThreeCapabilitiesAndRemainsMockOnly() throws {
        let adapter = try adapter(state(nil, nil))
        XCTAssertEqual(adapter.descriptor.identifier, "mock-poweruiagent-native-target")
        XCTAssertEqual(adapter.descriptor.revision, "CG-P08-006-mock-v1")
        XCTAssertEqual(adapter.descriptor.source, .mock)
        XCTAssertEqual(adapter.descriptor.capabilities, NativeTargetCapability.allCases)
        XCTAssertFalse(adapter.descriptor.productionAvailable)
        XCTAssertFalse(adapter.descriptor.executionAuthorized)
    }

    func testSimulationMustBeExplicitForEveryOperation() throws {
        let host = try host()
        let original = try state(nil, nil)
        let adapter = MockNativeTargetAdapter(host: host, initialState: original)
        XCTAssertThrowsError(try adapter.readTarget(host: host, now: 1)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .simulationRequired)
        }
        let fixture = MockNativeTargetAdapter(host: host, initialState: original, simulationAllowed: true)
        let observation = try fixture.readTarget(host: host, now: 1)
        XCTAssertThrowsError(try adapter.registerTarget(state(true, 80),
            expectedCurrentState: original, basedOn: observation, host: host, now: 2)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .simulationRequired)
        }
        XCTAssertThrowsError(try adapter.restoreOriginalTarget(original,
            expectedCurrentState: state(true, 80), basedOn: observation, host: host, now: 3)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .simulationRequired)
        }
    }

    func testReadbackDoesNotInferRegistrationFromTargetPercent() throws {
        let original = try state(false, 80)
        let adapter = try adapter(original)
        let read = try adapter.readTarget(host: host(), now: 1)
        XCTAssertEqual(read.preferenceState, original)
        XCTAssertEqual(read.registration, .notRegistered)
        XCTAssertEqual(read.source, .mock)
        XCTAssertFalse(read.physicalMachineVerified)
        XCTAssertFalse(read.executionAuthorized)
    }

    func testRegistrationRequiresFreshIndependentObservationAndReadback() throws {
        let original = try state(nil, nil)
        let target = try state(true, 80)
        let adapter = try adapter(original)
        let before = try adapter.readTarget(host: host(), now: 1)
        let ack = try adapter.registerTarget(target, expectedCurrentState: original,
            basedOn: before, host: host(), now: 2)
        XCTAssertEqual(ack.operation, .registerTarget)
        XCTAssertEqual(ack.status, .acknowledged)
        XCTAssertFalse(ack.executionAuthorized)
        let after = try adapter.readTarget(host: host(), now: 3)
        XCTAssertEqual(after.preferenceState, target)
        XCTAssertEqual(after.registration, .registered)
        XCTAssertEqual(after.sequence, ack.sequence)
        XCTAssertGreaterThan(after.acquiredAt, ack.acknowledgedAt)
    }

    func testTargetRangeMatchesDocumentedUserFacingRange() throws {
        let original = try state(nil, nil)
        let invalid101 = try JSONDecoder().decode(NativeLimitPreferenceState.self,
            from: Data("{\"featureEnabled\":true,\"targetPercent\":101}".utf8))
        for invalidState in [try state(true, 79), invalid101] {
            let adapter = try adapter(original)
            let before = try adapter.readTarget(host: host(), now: 1)
            XCTAssertThrowsError(try adapter.registerTarget(invalidState,
                expectedCurrentState: original, basedOn: before, host: host(), now: 2)) {
                XCTAssertEqual($0 as? NativeTargetAdapterError, .invalidTarget)
            }
        }
        let disabled = try adapter(original)
        let before = try disabled.readTarget(host: host(), now: 1)
        XCTAssertThrowsError(try disabled.registerTarget(state(false, 80),
            expectedCurrentState: original, basedOn: before, host: host(), now: 2)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .invalidTarget)
        }
    }

    func testStaleOrSupersededReadbackCannotAuthorizeRegistration() throws {
        let original = try state(nil, nil)
        let adapter = try adapter(original)
        let first = try adapter.readTarget(host: host(), now: 1)
        _ = try adapter.readTarget(host: host(), now: 2)
        XCTAssertThrowsError(try adapter.registerTarget(state(true, 80),
            expectedCurrentState: original, basedOn: first, host: host(), now: 3)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .staleObservation)
        }
    }

    func testHostMismatchAndExternalStateChangeFailClosed() throws {
        let original = try state(nil, nil)
        let adapter = try adapter(original)
        let read = try adapter.readTarget(host: host(), now: 1)
        XCTAssertThrowsError(try adapter.registerTarget(state(true, 80),
            expectedCurrentState: original, basedOn: read,
            host: host("27.2.1", model: "Mac14,9"), now: 2)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .hostMismatch)
        }

        let changed = try state(false, nil)
        adapter.injectExternalStateForTesting(changed, registration: .notRegistered)
        XCTAssertThrowsError(try adapter.registerTarget(state(true, 80),
            expectedCurrentState: original, basedOn: read, host: host(), now: 3)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .staleObservation)
        }
    }

    func testRegistrationAcknowledgementMismatchIsDetectedByIndependentReadback() throws {
        let original = try state(nil, nil)
        let target = try state(true, 80)
        let adapter = try adapter(original, fault: .registrationReadbackMismatch)
        let before = try adapter.readTarget(host: host(), now: 1)
        let ack = try adapter.registerTarget(target, expectedCurrentState: original,
            basedOn: before, host: host(), now: 2)
        XCTAssertEqual(ack.status, .acknowledged)
        let after = try adapter.readTarget(host: host(), now: 3)
        XCTAssertEqual(after.preferenceState, original)
        XCTAssertEqual(after.registration, .unknown)
        XCTAssertNotEqual(after.preferenceState, ack.requestedState)
    }

    func testRegistrationRejectionDoesNotMutateMockState() throws {
        let original = try state(nil, nil)
        let adapter = try adapter(original, fault: .rejectRegistration)
        let before = try adapter.readTarget(host: host(), now: 1)
        XCTAssertThrowsError(try adapter.registerTarget(state(true, 80),
            expectedCurrentState: original, basedOn: before, host: host(), now: 2)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .registrationRejected)
        }
        let after = try adapter.readTarget(host: host(), now: 3)
        XCTAssertEqual(after.preferenceState, original)
        XCTAssertEqual(after.registration, .notRegistered)
    }

    func testRestorePreservesOriginallyAbsentPreferenceKeys() throws {
        let original = try state(nil, nil)
        let target = try state(true, 85)
        let adapter = try adapter(original)
        let before = try adapter.readTarget(host: host(), now: 1)
        _ = try adapter.registerTarget(target, expectedCurrentState: original,
            basedOn: before, host: host(), now: 2)
        let applied = try adapter.readTarget(host: host(), now: 3)
        let ack = try adapter.restoreOriginalTarget(original, expectedCurrentState: target,
            basedOn: applied, host: host(), now: 4)
        XCTAssertEqual(ack.operation, .restoreOriginalTarget)
        let restored = try adapter.readTarget(host: host(), now: 5)
        XCTAssertEqual(restored.preferenceState.featureEnabled, nil)
        XCTAssertEqual(restored.preferenceState.targetPercent, nil)
        XCTAssertEqual(restored.registration, .notRegistered)
    }

    func testRestorePreservesOriginalDisabledPreferenceAndValue() throws {
        let original = try state(false, 90)
        let target = try state(true, 80)
        let adapter = try adapter(original)
        let before = try adapter.readTarget(host: host(), now: 1)
        _ = try adapter.registerTarget(target, expectedCurrentState: original,
            basedOn: before, host: host(), now: 2)
        let applied = try adapter.readTarget(host: host(), now: 3)
        _ = try adapter.restoreOriginalTarget(original, expectedCurrentState: target,
            basedOn: applied, host: host(), now: 4)
        let restored = try adapter.readTarget(host: host(), now: 5)
        XCTAssertEqual(restored.preferenceState, original)
        XCTAssertEqual(restored.registration, .notRegistered)
    }

    func testExternalChangeBeforeRestoreIsNotOverwritten() throws {
        let original = try state(nil, nil)
        let target = try state(true, 80)
        let adapter = try adapter(original)
        let before = try adapter.readTarget(host: host(), now: 1)
        _ = try adapter.registerTarget(target, expectedCurrentState: original,
            basedOn: before, host: host(), now: 2)
        let applied = try adapter.readTarget(host: host(), now: 3)
        let external = try state(true, 90)
        adapter.injectExternalStateForTesting(external, registration: .registered)
        XCTAssertThrowsError(try adapter.restoreOriginalTarget(original,
            expectedCurrentState: target, basedOn: applied, host: host(), now: 4)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .staleObservation)
        }
        let current = try adapter.readTarget(host: host(), now: 5)
        XCTAssertEqual(current.preferenceState, external)
    }

    func testRestoreReadbackMismatchRemainsUnverified() throws {
        let original = try state(nil, nil)
        let target = try state(true, 80)
        let adapter = try adapter(original, fault: .restoreReadbackMismatch)
        let before = try adapter.readTarget(host: host(), now: 1)
        _ = try adapter.registerTarget(target, expectedCurrentState: original,
            basedOn: before, host: host(), now: 2)
        let applied = try adapter.readTarget(host: host(), now: 3)
        let ack = try adapter.restoreOriginalTarget(original, expectedCurrentState: target,
            basedOn: applied, host: host(), now: 4)
        XCTAssertEqual(ack.status, .acknowledged)
        let after = try adapter.readTarget(host: host(), now: 5)
        XCTAssertEqual(after.preferenceState, target)
        XCTAssertEqual(after.registration, .unknown)
    }

    func testRestoreRejectionDoesNotMutateMockState() throws {
        let original = try state(nil, nil)
        let target = try state(true, 80)
        let adapter = try adapter(original, fault: .rejectRestore)
        let before = try adapter.readTarget(host: host(), now: 1)
        _ = try adapter.registerTarget(target, expectedCurrentState: original,
            basedOn: before, host: host(), now: 2)
        let applied = try adapter.readTarget(host: host(), now: 3)
        XCTAssertThrowsError(try adapter.restoreOriginalTarget(original,
            expectedCurrentState: target, basedOn: applied, host: host(), now: 4)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .restoreRejected)
        }
        let after = try adapter.readTarget(host: host(), now: 5)
        XCTAssertEqual(after.preferenceState, target)
        XCTAssertEqual(after.registration, .registered)
    }

    func testClockMustIncreaseStrictlyAndObservationsExpire() throws {
        let original = try state(nil, nil)
        let firstAdapter = try adapter(original)
        _ = try firstAdapter.readTarget(host: host(), now: 1)
        XCTAssertThrowsError(try firstAdapter.readTarget(host: host(), now: 1)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .invalidClock)
        }

        let another = try adapter(original)
        let read = try another.readTarget(host: host(), now: 1)
        XCTAssertThrowsError(try another.registerTarget(state(true, 80),
            expectedCurrentState: original, basedOn: read, host: host(), now: 12)) {
            XCTAssertEqual($0 as? NativeTargetAdapterError, .staleObservation)
        }
    }
}
#endif

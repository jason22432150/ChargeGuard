import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardMonitoring
import ChargeGuardHardware

final class HardwareBackendTests: XCTestCase {
    func snapshot(_ soc: Double = 95, source: ReadingSource = .mock,
                  connection: AdapterConnection = .connected) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: source, presence: .present,
              powerSource: .adapter, chargePercent: soc, isCharging: false, adapterConnection: connection)
    }
    func mock(_ fault: MockHardwareFault = .none) throws -> MockHardwareBackend {
        try .init(snapshot: snapshot(), simulationAllowed: true, fault: fault)
    }
    func testReadOnlyResolverNeverWrites() throws {
        let host = HostIdentity(platform: .macOS, osVersion: "27.2.1", osBuild: "26B131",
            model: "Mac14,10", processArchitecture: .arm64, arm64Available: true, translated: false)
        let report = CompatibilityMatrix.evaluate(host: host, snapshot: snapshot(source: .ioPowerSources))
        var backend = BackendResolver.production(for: report, reader: MockBatteryReader(scenario: .holding))
        XCTAssertEqual(backend.kind, .readOnly)
        for command in [HardwareCommand.allowCharging, .inhibitCharging, .forceDischarge, .restoreAdapter, .restoreSystem] {
            XCTAssertThrowsError(try backend.execute(.init(command: command), now: 0)) {
                XCTAssertEqual($0 as? HardwareError, .controlUnavailable)
            }
        }
        let observed = try backend.readback(now: 1)
        XCTAssertEqual(observed.chargingPermission, .unknown)
        XCTAssertEqual(observed.supplyMode, .unknown)
        XCTAssertFalse(observed.executionAuthorized)
    }
    func testMockRequiresExplicitOptInAndMockSource() throws {
        XCTAssertThrowsError(try MockHardwareBackend(snapshot: snapshot(source: .ioPowerSources), simulationAllowed: true))
        let denied = try MockHardwareBackend(snapshot: snapshot())
        XCTAssertThrowsError(try denied.execute(.init(command: .forceDischarge), now: 0))
        XCTAssertEqual(try denied.readback(now: 1).revision, 0)
    }
    func testForceRestoreAndReleaseVerifiedSeparately() throws {
        let backend = try mock()
        let force = HardwareRequest(command: .forceDischarge)
        let ack = try backend.execute(force, now: 0)
        let r = try backend.readback(now: 1)
        XCTAssertEqual(r.supplyMode, .forcedBattery)
        XCTAssertFalse(ack.executionAuthorized)
        XCTAssertTrue(HardwareReadbackVerifier.confirms(force, acknowledgement: ack, readback: r, now: 1))
        let restore = HardwareRequest(command: .restoreAdapter, inhibitCharging: true)
        let restored = try backend.execute(restore, now: 2)
        let rb = try backend.readback(now: 3)
        XCTAssertEqual(rb.chargingPermission, .inhibited)
        XCTAssertTrue(HardwareReadbackVerifier.confirms(restore, acknowledgement: restored, readback: rb, now: 3))
        let release = HardwareRequest(command: .restoreSystem)
        let released = try backend.execute(release, now: 4)
        let final = try backend.readback(now: 5)
        XCTAssertTrue(HardwareReadbackVerifier.confirms(release, acknowledgement: released, readback: final, now: 5))
        XCTAssertEqual(final.chargingPermission, .systemManaged)
        XCTAssertEqual(final.snapshot.chargePercent, 95)
    }
    func testAcknowledgementWithoutApplicationCannotVerify() throws {
        let backend = try mock(.acknowledgeWithoutApplying)
        let request = HardwareRequest(command: .forceDischarge)
        let ack = try backend.execute(request, now: 0)
        XCTAssertEqual(ack.status, .acknowledged)
        XCTAssertFalse(HardwareReadbackVerifier.confirms(request, acknowledgement: ack, readback: try backend.readback(now: 1), now: 1))
    }
    func testLostAcknowledgementAfterApplyLocksFurtherCommands() throws {
        let backend = try mock(.loseAcknowledgementAfterApply)
        let request = HardwareRequest(command: .forceDischarge)
        let ack = try backend.execute(request, now: 0)
        XCTAssertEqual(ack.status, .uncertain)
        let observed = try backend.readback(now: 1)
        XCTAssertEqual(observed.supplyMode, .forcedBattery)
        XCTAssertFalse(HardwareReadbackVerifier.confirms(request, acknowledgement: ack, readback: observed, now: 1))
        XCTAssertThrowsError(try backend.execute(.init(command: .restoreSystem), now: 2)) {
            XCTAssertEqual($0 as? HardwareError, .reviewRequired)
        }
    }
    func testRejectedOperationAndUnavailableReadback() throws {
        let rejected = try mock(.rejectBeforeApply)
        let ack = try rejected.execute(.init(command: .forceDischarge), now: 0)
        XCTAssertEqual(ack.status, .rejected)
        XCTAssertEqual(try rejected.readback(now: 1).revision, 0)
        let unavailable = try mock(.readbackUnavailable)
        _ = try unavailable.execute(.init(command: .inhibitCharging), now: 0)
        XCTAssertThrowsError(try unavailable.readback(now: 1))
    }
    func testReadbackFaultTimingDistinguishesPreflightAndPostApply() throws {
        let post = try mock(.readbackUnavailable)
        XCTAssertEqual(try post.readback(now: 0).revision, 0)
        let ack = try post.execute(.init(command: .inhibitCharging), now: 1)
        XCTAssertEqual(ack.status, .acknowledged)
        XCTAssertThrowsError(try post.readback(now: 2)) {
            XCTAssertEqual($0 as? HardwareError, .readbackUnavailable)
        }
        XCTAssertThrowsError(try post.execute(.init(command: .allowCharging), now: 3)) {
            XCTAssertEqual($0 as? HardwareError, .reviewRequired)
        }
        let pre = try mock(.initialReadbackUnavailable)
        XCTAssertThrowsError(try pre.readback(now: 0)) {
            XCTAssertEqual($0 as? HardwareError, .readbackUnavailable)
        }
        XCTAssertThrowsError(try pre.execute(.init(command: .inhibitCharging), now: 1)) {
            XCTAssertEqual($0 as? HardwareError, .reviewRequired)
        }
    }
    func testReadbackCorrelationAndFreshness() throws {
        let backend = try mock()
        let request = HardwareRequest(command: .allowCharging)
        let ack = try backend.execute(request, now: 0)
        let same = try backend.readback(now: 0)
        XCTAssertFalse(HardwareReadbackVerifier.confirms(request, acknowledgement: ack, readback: same, now: 0))
        let fresh = try backend.readback(now: 1)
        XCTAssertTrue(HardwareReadbackVerifier.confirms(request, acknowledgement: ack, readback: fresh, now: 1))
        XCTAssertFalse(HardwareReadbackVerifier.confirms(request, acknowledgement: ack, readback: fresh, now: 10))
        XCTAssertFalse(HardwareReadbackVerifier.confirms(request, acknowledgement: ack, readback: fresh, now: 0))
        let other = try mock()
        _ = try other.execute(request, now: 0)
        XCTAssertFalse(HardwareReadbackVerifier.confirms(request, acknowledgement: ack, readback: try other.readback(now: 1), now: 1))
        let altered = HardwareRequest(id: request.id, command: .allowCharging, inhibitCharging: true)
        XCTAssertFalse(HardwareReadbackVerifier.confirms(altered, acknowledgement: ack, readback: fresh, now: 1))
    }
    func testReplayAndClockRegression() throws {
        let backend = try mock()
        let request = HardwareRequest(command: .inhibitCharging)
        _ = try backend.execute(request, now: 1)
        XCTAssertThrowsError(try backend.execute(request, now: 2)) {
            XCTAssertEqual($0 as? HardwareError, .replayedRequest)
        }
        XCTAssertThrowsError(try backend.readback(now: 0))
        XCTAssertThrowsError(try backend.execute(.init(command: .restoreSystem), now: 3))
    }
    func testBoundedRequestCapacityDoesNotEvict() throws {
        let backend = try mock()
        let first = HardwareRequest(command: .inhibitCharging)
        _ = try backend.execute(first, now: 0)
        _ = try backend.readback(now: 1)
        for i in 1..<MockHardwareBackend.maximumRequests {
            _ = try backend.execute(.init(command: .inhibitCharging), now: Double(i * 2))
            _ = try backend.readback(now: Double(i * 2 + 1))
        }
        XCTAssertThrowsError(try backend.execute(.init(command: .restoreSystem), now: 600)) {
            XCTAssertEqual($0 as? HardwareError, .capacityExceeded)
        }
        XCTAssertThrowsError(try backend.execute(first, now: 600)) {
            XCTAssertEqual($0 as? HardwareError, .replayedRequest)
        }
    }
    func testOutstandingOperationRequiresLaterReadback() throws {
        let backend = try mock()
        let first = HardwareRequest(command: .forceDischarge)
        let ack = try backend.execute(first, now: 0)
        let second = HardwareRequest(command: .restoreAdapter, inhibitCharging: true)
        XCTAssertThrowsError(try backend.execute(second, now: 0))
        let same = try backend.readback(now: 0)
        XCTAssertFalse(HardwareReadbackVerifier.confirms(first, acknowledgement: ack, readback: same, now: 0))
        XCTAssertThrowsError(try backend.execute(second, now: 0))
        let fresh = try backend.readback(now: 1)
        XCTAssertTrue(HardwareReadbackVerifier.confirms(first, acknowledgement: ack, readback: fresh, now: 1))
        let next = try backend.execute(second, now: 2)
        XCTAssertTrue(HardwareReadbackVerifier.confirms(second, acknowledgement: next,
            readback: try backend.readback(now: 3), now: 3))
    }
    func testTimeoutAndFaultsLatchReview() throws {
        let timed = try mock()
        let request = HardwareRequest(command: .forceDischarge)
        let ack = try timed.execute(request, now: 0)
        let late = try timed.readback(now: 10)
        XCTAssertFalse(HardwareReadbackVerifier.confirms(request, acknowledgement: ack, readback: late, now: 10))
        XCTAssertThrowsError(try timed.execute(.init(command: .restoreSystem), now: 11)) {
            XCTAssertEqual($0 as? HardwareError, .reviewRequired)
        }
        for fault in [MockHardwareFault.acknowledgeWithoutApplying, .rejectBeforeApply, .readbackUnavailable] {
            let backend = try mock(fault)
            _ = try backend.execute(.init(command: .forceDischarge), now: 0)
            _ = try? backend.readback(now: 1)
            XCTAssertThrowsError(try backend.execute(.init(command: .restoreSystem), now: 2)) {
                XCTAssertEqual($0 as? HardwareError, .reviewRequired)
            }
        }
    }
    func testLowBatteryAndThermalConstraint() throws {
        let low = try MockHardwareBackend(snapshot: snapshot(20), simulationAllowed: true)
        XCTAssertThrowsError(try low.execute(.init(command: .forceDischarge), now: 0))
        let disconnected = try MockHardwareBackend(snapshot: snapshot(connection: .disconnected), simulationAllowed: true)
        XCTAssertThrowsError(try disconnected.execute(.init(command: .forceDischarge), now: 0))
        let backend = try mock()
        XCTAssertThrowsError(try backend.execute(.init(command: .forceDischarge, inhibitCharging: true), now: 0))
        _ = try backend.execute(.init(command: .forceDischarge), now: 1)
        XCTAssertThrowsError(try backend.execute(.init(command: .allowCharging), now: 2))
        XCTAssertThrowsError(try backend.execute(.init(command: .restoreSystem, inhibitCharging: true), now: 3))
    }
}

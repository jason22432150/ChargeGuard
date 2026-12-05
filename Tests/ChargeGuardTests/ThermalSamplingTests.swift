import Foundation
import XCTest
import ChargeGuardCore
@testable import ChargeGuardHardware

final class ThermalSamplingTests: XCTestCase {
    func simulation() throws -> ThermalSamplingSession {
        try .init(mode: .simulation, simulationAllowed: true)
    }
    func snapshot(_ value: Double? = 36) -> BatterySnapshot {
        .init(sampledAt: Date(timeIntervalSince1970: 0), source: .ioPowerSources, presence: .present,
              details: .init(sampledAt: Date(timeIntervalSince1970: 1),
                  temperature: value.map { .init(value: $0, unit: "C", source: "AppleSmartBattery.Temperature") }))
    }
    func testRateLimitSinglePendingAndDuplicateCompletion() throws {
        let s = try simulation()
        let t = try XCTUnwrap(s.begin(now: 0))
        XCTAssertNil(try s.begin(now: 1))
        let r = try s.completeSimulation(t, sample: .init(celsius: 36, acquiredAt: 1), now: 2)
        XCTAssertEqual(r.state, .fresh)
        XCTAssertEqual(r.windowStartedAt, 0)
        XCTAssertThrowsError(try s.completeSimulation(t, sample: .init(celsius: 35, acquiredAt: 1), now: 3))
        XCTAssertNil(try s.begin(now: 9.999))
        XCTAssertEqual(try s.simulationSample(now: 9.999)?.acquiredAt, 1)
        let next = try XCTUnwrap(s.begin(now: 10))
        XCTAssertNotEqual(next, t)
        XCTAssertNil(try s.simulationSample(now: 10))
    }
    func testTimeoutAndLateResultCannotResurrectEvidence() throws {
        let s = try simulation()
        let t = try XCTUnwrap(s.begin(now: 0))
        XCTAssertThrowsError(try s.completeSimulation(t, sample: .init(celsius: 36, acquiredAt: 1), now: 5))
        XCTAssertEqual(try s.tick(now: 5).reason, .requestTimeout)
        XCTAssertNil(try s.begin(now: 9))
        let next = try XCTUnwrap(s.begin(now: 10))
        XCTAssertThrowsError(try s.completeSimulation(t, sample: .init(celsius: 36, acquiredAt: 10), now: 10))
        XCTAssertEqual(try s.tick(now: 10).state, .awaitingSample)
        XCTAssertEqual(try s.completeSimulation(next, sample: .init(celsius: 38, acquiredAt: 10), now: 11).state, .fresh)
    }
    func testFreshnessUsesWindowStartNotDelivery() throws {
        let s = try simulation()
        let t = try XCTUnwrap(s.begin(now: 0))
        _ = try s.completeSimulation(t, sample: .init(celsius: 37, acquiredAt: 3), now: 4)
        XCTAssertNotNil(try s.simulationSample(now: 59.999))
        let expired = try s.tick(now: 60)
        XCTAssertEqual(expired.state, .stale)
        XCTAssertNil(expired.evidence)
        XCTAssertNil(try s.simulationSample(now: 60))
    }
    func testSleepWakeEpochAndForeignTicketIsolation() throws {
        let s = try simulation()
        let t = try XCTUnwrap(s.begin(now: 0))
        let sleeping = try s.sleep(now: 1)
        XCTAssertEqual(sleeping.state, .sleeping)
        XCTAssertNil(try s.begin(now: 2))
        XCTAssertEqual(try s.sleep(now: 3).generation, sleeping.generation)
        let wake = try s.wake(now: 4)
        XCTAssertEqual(wake.reason, .wake)
        XCTAssertGreaterThan(wake.generation, t.generation)
        let next = try XCTUnwrap(s.begin(now: 4))
        let foreign = try XCTUnwrap(simulation().begin(now: 4))
        for invalid in [t, foreign] {
            XCTAssertThrowsError(try s.completeSimulation(invalid, sample: .init(celsius: 37, acquiredAt: 4), now: 4))
        }
        XCTAssertEqual(try s.completeSimulation(next, sample: .init(celsius: 38, acquiredAt: 4), now: 5).state, .fresh)
        XCTAssertEqual(try s.wake(now: 6).state, .unavailable)
        XCTAssertNil(try s.simulationSample(now: 6))
    }
    func testOldSampleAndInvalidEvidenceClearPreviousValue() throws {
        let s = try simulation()
        let t = try XCTUnwrap(s.begin(now: 0))
        _ = try s.completeSimulation(t, sample: .init(celsius: 36, acquiredAt: 0), now: 1)
        let next = try XCTUnwrap(s.begin(now: 10))
        XCTAssertEqual(try s.completeSimulation(next, sample: .init(celsius: 36, acquiredAt: 0), now: 11).reason,
                       .outsideRequestWindow)
        XCTAssertNil(try s.simulationSample(now: 11))
        let third = try XCTUnwrap(s.begin(now: 20))
        let invalid = try s.completeSimulation(third, sample: .init(celsius: .nan, acquiredAt: 20), now: 20)
        XCTAssertEqual(invalid.state, .unavailable)
        XCTAssertEqual(invalid.evidence?.status, .invalidValue)
        XCTAssertNil(try s.simulationSample(now: 20))
    }
    func testClockFaultIsSticky() throws {
        for invalid in [Double.nan, .infinity, -1, 0] {
            let s = try simulation()
            _ = try s.begin(now: 1)
            XCTAssertThrowsError(try s.tick(now: invalid))
            XCTAssertThrowsError(try s.wake(now: 2))
            XCTAssertThrowsError(try s.begin(now: 3))
        }
    }
    func testRegistryCannotProduceSimulationSample() throws {
        XCTAssertThrowsError(try ThermalSamplingSession(mode: .simulation))
        let s = try ThermalSamplingSession()
        let t = try XCTUnwrap(s.begin(now: 0))
        XCTAssertThrowsError(try s.completeSimulation(t, sample: .init(celsius: 36, acquiredAt: 0), now: 0))
        let r = try s.completeRegistry(t, snapshot: snapshot(), now: 1)
        XCTAssertEqual(r.state, .fresh)
        XCTAssertEqual(r.evidence?.status, .diagnosticOnly)
        XCTAssertFalse(r.physicalPolicyAvailable)
        XCTAssertFalse(r.executionAuthorized)
        XCTAssertNil(try s.simulationSample(now: 1))
        let next = try XCTUnwrap(s.begin(now: 10))
        let missing = try s.completeRegistry(next, snapshot: snapshot(nil), now: 11)
        XCTAssertEqual(missing.state, .unavailable)
        XCTAssertNil(missing.evidence?.candidateCelsius)
    }
    final class Reader: BatteryReading {
        let value: BatterySnapshot
        var calls = 0
        init(_ value: BatterySnapshot) { self.value = value }
        func snapshot() -> BatterySnapshot { calls += 1; return value }
    }
    func testSynchronousAdapterDoesNotReadWhileAsleepOrNotDue() throws {
        var now = 0.0
        let reader = Reader(snapshot())
        let s = try RegistryThermalSampler(reader: reader, clock: { now })
        XCTAssertEqual(try s.poll().state, .fresh)
        now = 9
        XCTAssertEqual(try s.poll().state, .fresh)
        XCTAssertEqual(reader.calls, 1)
        _ = try s.sleep()
        now = 10
        XCTAssertEqual(try s.poll().state, .sleeping)
        XCTAssertEqual(reader.calls, 1)
        _ = try s.wake()
        XCTAssertEqual(try s.poll().state, .fresh)
        XCTAssertEqual(reader.calls, 2)
    }
    func testSlowRegistryReadReturnsUnavailable() throws {
        var times = [0.0, 5.0]
        let reader = Reader(snapshot())
        let s = try RegistryThermalSampler(reader: reader, clock: { times.removeFirst() })
        let result = try s.poll()
        XCTAssertEqual(result.state, .unavailable)
        XCTAssertEqual(result.reason, .requestTimeout)
        XCTAssertNil(result.evidence)
        XCTAssertEqual(reader.calls, 1)
    }
}

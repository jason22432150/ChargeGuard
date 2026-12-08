import Foundation
import XCTest

#if os(macOS)
import SystemConfiguration
import Darwin

// R28: test-only, read-only SDK/runtime probe. No identity is printed,
// persisted or used to authorize a request. Headless CI may have no console.
final class NativeConsoleObservationTests: XCTestCase {
    private enum Observation: Equatable {
        case unknown
        case uid(uid_t)
    }

    private func classify(hasConsole: Bool, uid: uid_t) -> Observation {
        guard hasConsole, uid != 0, uid != uid_t.max else { return .unknown }
        return .uid(uid)
    }

    func testUnknownConsoleEvidenceIsNotAnIdentity() {
        XCTAssertEqual(classify(hasConsole: false, uid: 501), .unknown)
        XCTAssertEqual(classify(hasConsole: true, uid: 0), .unknown)
        XCTAssertEqual(classify(hasConsole: true, uid: uid_t.max), .unknown)
        XCTAssertEqual(classify(hasConsole: true, uid: 501), .uid(501))
    }

    // Snapshot evidence is diagnostic only. The age budget is a fixture
    // parameter, not a production freshness policy or trusted clock.
    private enum SnapshotFailure: String, Equatable {
        case registration, invalidClock, stale, notificationCleanup
    }

    private func exerciseSnapshot(
        register: () -> Bool,
        clear: () -> Bool,
        clock: () -> TimeInterval,
        sample: () -> (Bool, uid_t),
        maxAge: TimeInterval
    ) -> (observation: Observation, failures: [SnapshotFailure]) {
        var observation = Observation.unknown
        var failures: [SnapshotFailure] = []
        func probe() {
            defer {
                if !clear() { failures.append(.notificationCleanup) }
            }
            guard register() else {
                failures.append(.registration)
                return
            }
            let before = clock()
            guard before.isFinite, before >= 0, maxAge.isFinite, maxAge >= 0 else {
                failures.append(.invalidClock)
                return
            }
            let (present, uid) = sample()
            let after = clock()
            guard after.isFinite, after >= before else {
                failures.append(.invalidClock)
                return
            }
            guard after - before <= maxAge else {
                failures.append(.stale)
                return
            }
            observation = classify(hasConsole: present, uid: uid)
        }
        probe()
        // Never publish a candidate after a failed cleanup.
        if !failures.isEmpty { observation = .unknown }
        return (observation, failures)
    }

    // R29/R35: real public APIs, no callback or run loop.
    func testConsoleNotificationRegistrationAndCleanup() throws {
        let store = try XCTUnwrap(SCDynamicStoreCreate(nil,
            "ChargeGuard.ConsoleObservationTests" as CFString, nil, nil))
        let key = SCDynamicStoreKeyCreateConsoleUser(nil)
        var actual: (Bool, uid_t)?
        let result = exerciseSnapshot(
            register: { SCDynamicStoreSetNotificationKeys(store, [key] as CFArray, nil) },
            clear: { SCDynamicStoreSetNotificationKeys(store, [] as CFArray, nil) },
            clock: { ProcessInfo.processInfo.systemUptime },
            sample: {
                var uid = uid_t.max
                let present = SCDynamicStoreCopyConsoleUser(store, &uid, nil) != nil
                actual = (present, uid)
                return (present, uid)
            },
            maxAge: .greatestFiniteMagnitude
        )
        XCTAssertEqual(result.failures, [])
        let (present, uid) = try XCTUnwrap(actual)
        switch result.observation {
        case .unknown:
            XCTAssertTrue(!present || uid == 0 || uid == uid_t.max)
        case .uid(let observed):
            XCTAssertTrue(present && observed == uid && observed != 0 && observed != uid_t.max)
        }
    }

    private func simulateSnapshot(
        registerOK: Bool = true, clearOK: Bool = true,
        before: TimeInterval = 10, after: TimeInterval = 11,
        present: Bool = true, uid: uid_t = 501, maxAge: TimeInterval = 1
    ) -> (observation: Observation, failures: [SnapshotFailure], calls: [String]) {
        var calls: [String] = []
        var ticks = [before, after]
        let result = exerciseSnapshot(
            register: { calls.append("register"); return registerOK },
            clear: { calls.append("clear"); return clearOK },
            clock: { calls.append("clock"); return ticks.isEmpty ? .nan : ticks.removeFirst() },
            sample: { calls.append("sample"); return (present, uid) },
            maxAge: maxAge
        )
        return (result.observation, result.failures, calls)
    }

    func testSnapshotFixtureRegistrationAndCleanupFailuresSuppressEvidence() {
        let failed = simulateSnapshot(registerOK: false, clearOK: false)
        XCTAssertEqual(failed.observation, .unknown)
        XCTAssertEqual(failed.failures, [.registration, .notificationCleanup])
        XCTAssertEqual(failed.calls, ["register", "clear"])
        let cleanup = simulateSnapshot(clearOK: false)
        XCTAssertEqual(cleanup.observation, .unknown)
        XCTAssertEqual(cleanup.failures, [.notificationCleanup])
        XCTAssertEqual(cleanup.calls, ["register", "clock", "sample", "clock", "clear"])
    }

    func testSnapshotFixtureUnknownAndValidEvidence() {
        for (present, uid) in [(false, uid_t(501)), (true, uid_t(0)), (true, uid_t.max)] {
            let result = simulateSnapshot(present: present, uid: uid)
            XCTAssertEqual(result.observation, .unknown)
            XCTAssertEqual(result.failures, [])
            XCTAssertEqual(result.calls, ["register", "clock", "sample", "clock", "clear"])
        }
        let result = simulateSnapshot()
        XCTAssertEqual(result.observation, .uid(501))
        XCTAssertEqual(result.failures, [])
        XCTAssertEqual(result.calls, ["register", "clock", "sample", "clock", "clear"])
    }

    func testSnapshotFixtureRejectsInvalidClockAndSlowObservation() {
        for before in [TimeInterval.nan, .infinity, -1] {
            let result = simulateSnapshot(before: before)
            XCTAssertEqual(result.observation, .unknown)
            XCTAssertEqual(result.failures, [.invalidClock])
            XCTAssertEqual(result.calls, ["register", "clock", "clear"])
        }
        for after in [TimeInterval.nan, .infinity, 9] {
            let result = simulateSnapshot(after: after)
            XCTAssertEqual(result.observation, .unknown)
            XCTAssertEqual(result.failures, [.invalidClock])
            XCTAssertEqual(result.calls, ["register", "clock", "sample", "clock", "clear"])
        }
        for budget in [TimeInterval.nan, .infinity, -1] {
            let result = simulateSnapshot(maxAge: budget)
            XCTAssertEqual(result.observation, .unknown)
            XCTAssertEqual(result.failures, [.invalidClock])
            XCTAssertEqual(result.calls, ["register", "clock", "clear"])
        }
        let slow = simulateSnapshot(after: 11.001)
        XCTAssertEqual(slow.observation, .unknown)
        XCTAssertEqual(slow.failures, [.stale])
        XCTAssertEqual(slow.calls, ["register", "clock", "sample", "clock", "clear"])
    }


    // R36: synchronous diagnostic-only model; no authorization or OS callback wiring.
    private struct DiagnosticEvidence {
        let observation: Observation
        let generation: UInt64
        let sampledAt: TimeInterval
    }

    private func currentDiagnostic(_ evidence: DiagnosticEvidence, generation: UInt64,
                                   now: TimeInterval, maxAge: TimeInterval) -> Observation {
        guard evidence.generation == generation,
              evidence.sampledAt.isFinite, evidence.sampledAt >= 0,
              now.isFinite, now >= evidence.sampledAt,
              maxAge.isFinite, maxAge >= 0,
              now - evidence.sampledAt <= maxAge else { return .unknown }
        return evidence.observation
    }

    func testDiagnosticEvidenceExpiresAfterReturn() {
        let evidence = DiagnosticEvidence(observation: simulateSnapshot().observation,
                                          generation: 1, sampledAt: 11)
        XCTAssertEqual(currentDiagnostic(evidence, generation: 1, now: 12, maxAge: 1), .uid(501))
        XCTAssertEqual(currentDiagnostic(evidence, generation: 1, now: 12.001, maxAge: 1), .unknown)
        for invalid in [TimeInterval.nan, .infinity, 10] {
            XCTAssertEqual(currentDiagnostic(evidence, generation: 1, now: invalid, maxAge: 1), .unknown)
        }
        for invalid in [TimeInterval.nan, .infinity, -1] {
            XCTAssertEqual(currentDiagnostic(evidence, generation: 1, now: 11, maxAge: invalid), .unknown)
        }
    }

    func testDiagnosticGenerationRejectsOldEvidenceEvenWhenUIDReturns() {
        let first = DiagnosticEvidence(observation: simulateSnapshot().observation,
                                       generation: 1, sampledAt: 11)
        let second = DiagnosticEvidence(observation: simulateSnapshot(uid: 502).observation,
                                        generation: 2, sampledAt: 11)
        let third = DiagnosticEvidence(observation: simulateSnapshot().observation,
                                       generation: 3, sampledAt: 11)
        XCTAssertEqual(currentDiagnostic(first, generation: 1, now: 11, maxAge: 1), .uid(501))
        XCTAssertEqual(currentDiagnostic(first, generation: 2, now: 11, maxAge: 1), .unknown)
        XCTAssertEqual(currentDiagnostic(second, generation: 2, now: 11, maxAge: 1), .uid(502))
        XCTAssertEqual(currentDiagnostic(first, generation: 3, now: 11, maxAge: 1), .unknown)
        XCTAssertEqual(currentDiagnostic(second, generation: 3, now: 11, maxAge: 1), .unknown)
        XCTAssertEqual(currentDiagnostic(third, generation: 3, now: 11, maxAge: 1), .uid(501))
    }

    func testDiagnosticTransitionRequiresFreshKnownSample() {
        let old = DiagnosticEvidence(observation: simulateSnapshot().observation,
                                     generation: 1, sampledAt: 11)
        XCTAssertEqual(currentDiagnostic(old, generation: 2, now: 11, maxAge: 1), .unknown)
        for observation in [simulateSnapshot(present: false).observation,
                            simulateSnapshot(clearOK: false).observation] {
            let refreshed = DiagnosticEvidence(observation: observation, generation: 2, sampledAt: 11)
            XCTAssertEqual(currentDiagnostic(refreshed, generation: 2, now: 11, maxAge: 1), .unknown)
        }
        let fresh = DiagnosticEvidence(observation: simulateSnapshot().observation,
                                       generation: 2, sampledAt: 11)
        XCTAssertEqual(currentDiagnostic(fresh, generation: 2, now: 11, maxAge: 1), .uid(501))
    }

    // R37: deterministic, in-memory generation producer fixture only.
    private struct FixtureGeneration {
        private(set) var current: UInt64?

        init(_ initial: UInt64 = 1) { current = initial }

        mutating func invalidate() { current = nil }

        mutating func transition() {
            guard let value = current else { return }
            let (next, overflow) = value.addingReportingOverflow(1)
            current = overflow ? nil : next
        }
    }

    // The snapshot closure includes its cleanup. A generation failure or
    // transition anywhere in that interval suppresses the candidate.
    private func captureDiagnostic(
        generation: () -> UInt64?,
        snapshot: () -> Observation,
        sampledAt: TimeInterval
    ) -> DiagnosticEvidence? {
        guard let start = generation() else { return nil }
        let observation = snapshot()
        guard let end = generation(), start == end,
              observation != .unknown,
              sampledAt.isFinite, sampledAt >= 0 else { return nil }
        return DiagnosticEvidence(observation: observation, generation: end,
                                  sampledAt: sampledAt)
    }

    func testDiagnosticCaptureRejectsTransitionDuringSnapshot() throws {
        var producer = FixtureGeneration()
        let stable = try XCTUnwrap(captureDiagnostic(
            generation: { producer.current },
            snapshot: { simulateSnapshot().observation }, sampledAt: 11))
        XCTAssertEqual(currentDiagnostic(stable, generation: 1, now: 11, maxAge: 1), .uid(501))
        let raced = captureDiagnostic(generation: { producer.current }, snapshot: {
            let result = simulateSnapshot().observation
            producer.transition()
            producer.transition() // A-B-A, even with the same observed UID.
            return result
        }, sampledAt: 11)
        XCTAssertNil(raced)
        XCTAssertEqual(producer.current, 3)
        XCTAssertEqual(currentDiagnostic(stable, generation: 3, now: 11, maxAge: 1), .unknown)
        let fresh = try XCTUnwrap(captureDiagnostic(
            generation: { producer.current },
            snapshot: { simulateSnapshot().observation }, sampledAt: 11))
        XCTAssertEqual(currentDiagnostic(fresh, generation: 3, now: 11, maxAge: 1), .uid(501))
    }

    func testDiagnosticCaptureRejectsGenerationFailureBeforeOrAfterSampling() {
        var producer = FixtureGeneration()
        let failed = captureDiagnostic(generation: { producer.current }, snapshot: {
            producer.invalidate()
            return simulateSnapshot().observation
        }, sampledAt: 11)
        XCTAssertNil(failed)
        producer.transition()
        XCTAssertNil(producer.current)
        var sampled = false
        let unavailable = captureDiagnostic(generation: { producer.current }, snapshot: {
            sampled = true
            return .uid(501)
        }, sampledAt: 11)
        XCTAssertNil(unavailable)
        XCTAssertFalse(sampled)
    }

    func testDiagnosticGenerationOverflowCannotReuseOldValues() throws {
        var producer = FixtureGeneration(UInt64.max - 1)
        producer.transition()
        let old = try XCTUnwrap(captureDiagnostic(
            generation: { producer.current },
            snapshot: { simulateSnapshot().observation }, sampledAt: 11))
        XCTAssertEqual(old.generation, UInt64.max)
        let exhausted = captureDiagnostic(generation: { producer.current }, snapshot: {
            producer.transition()
            return simulateSnapshot().observation
        }, sampledAt: 11)
        XCTAssertNil(exhausted)
        producer.transition()
        XCTAssertNil(producer.current)
        XCTAssertNil(captureDiagnostic(generation: { producer.current },
            snapshot: { simulateSnapshot().observation }, sampledAt: 11))
    }

    func testDiagnosticCaptureRequiresKnownSnapshotAndValidTime() {
        let producer = FixtureGeneration()
        for observation in [simulateSnapshot(present: false).observation,
                            simulateSnapshot(clearOK: false).observation] {
            XCTAssertNil(captureDiagnostic(generation: { producer.current },
                snapshot: { observation }, sampledAt: 11))
        }
        for time in [TimeInterval.nan, .infinity, -1] {
            XCTAssertNil(captureDiagnostic(generation: { producer.current },
                snapshot: { simulateSnapshot().observation }, sampledAt: time))
        }
    }

    // R38: process-local object identity is only a deterministic fixture
    // boundary. It is not a durable epoch, a trusted OS session, or a nonce.
    private final class FixtureObserverEpoch {}

    private struct ObserverDiagnostic {
        let epoch: FixtureObserverEpoch
        let evidence: DiagnosticEvidence
    }

    private func readObserverDiagnostic(
        _ value: ObserverDiagnostic, epoch: FixtureObserverEpoch?,
        generation: UInt64?, now: TimeInterval, maxAge: TimeInterval
    ) -> Observation {
        guard let epoch = epoch, value.epoch === epoch,
              let generation = generation else { return .unknown }
        return currentDiagnostic(value.evidence, generation: generation,
                                 now: now, maxAge: maxAge)
    }

    func testObserverRestartRejectsEvidenceEvenWhenGenerationAndUIDRepeat() throws {
        let firstEpoch = FixtureObserverEpoch()
        let restartedEpoch = FixtureObserverEpoch()
        let firstProducer = FixtureGeneration()
        let restartedProducer = FixtureGeneration()
        let old = ObserverDiagnostic(epoch: firstEpoch, evidence: try XCTUnwrap(
            captureDiagnostic(generation: { firstProducer.current },
                snapshot: { simulateSnapshot().observation }, sampledAt: 11)))
        let fresh = ObserverDiagnostic(epoch: restartedEpoch, evidence: try XCTUnwrap(
            captureDiagnostic(generation: { restartedProducer.current },
                snapshot: { simulateSnapshot().observation }, sampledAt: 11)))
        XCTAssertEqual(old.evidence.generation, fresh.evidence.generation)
        XCTAssertEqual(old.evidence.observation, fresh.evidence.observation)
        XCTAssertEqual(readObserverDiagnostic(old, epoch: firstEpoch,
            generation: firstProducer.current, now: 11, maxAge: 1), .uid(501))
        XCTAssertEqual(readObserverDiagnostic(old, epoch: nil,
            generation: nil, now: 11, maxAge: 1), .unknown)
        XCTAssertEqual(readObserverDiagnostic(old, epoch: restartedEpoch,
            generation: restartedProducer.current, now: 11, maxAge: 1), .unknown)
        XCTAssertEqual(readObserverDiagnostic(fresh, epoch: restartedEpoch,
            generation: restartedProducer.current, now: 11, maxAge: 1), .uid(501))
    }

    func testObservedCoalescedHintInvalidatesEvidenceWithoutCountingTransitions() throws {
        let epoch = FixtureObserverEpoch()
        var producer = FixtureGeneration()
        let old = ObserverDiagnostic(epoch: epoch, evidence: try XCTUnwrap(
            captureDiagnostic(generation: { producer.current },
                snapshot: { simulateSnapshot().observation }, sampledAt: 11)))
        // A delivered hint may represent multiple transitions. Do not infer
        // their count, order, affected UID, or logout from this fixture.
        producer.transition()
        XCTAssertEqual(readObserverDiagnostic(old, epoch: epoch,
            generation: producer.current, now: 11, maxAge: 1), .unknown)
        let fresh = ObserverDiagnostic(epoch: epoch, evidence: try XCTUnwrap(
            captureDiagnostic(generation: { producer.current },
                snapshot: { simulateSnapshot().observation }, sampledAt: 11)))
        XCTAssertEqual(readObserverDiagnostic(fresh, epoch: epoch,
            generation: producer.current, now: 11, maxAge: 1), .uid(501))
    }

    func testKnownObserverGapRejectsLateEvidenceUntilNewEpochAndSample() throws {
        let epoch = FixtureObserverEpoch()
        var producer = FixtureGeneration()
        let old = ObserverDiagnostic(epoch: epoch, evidence: try XCTUnwrap(
            captureDiagnostic(generation: { producer.current },
                snapshot: { simulateSnapshot().observation }, sampledAt: 11)))
        producer.invalidate() // Explicitly detected gap, not silent event loss.
        producer.transition()
        XCTAssertEqual(readObserverDiagnostic(old, epoch: epoch,
            generation: producer.current, now: 11, maxAge: 1), .unknown)
        XCTAssertNil(captureDiagnostic(generation: { producer.current },
            snapshot: { simulateSnapshot().observation }, sampledAt: 11))
        let restartedEpoch = FixtureObserverEpoch()
        let restarted = FixtureGeneration()
        XCTAssertEqual(readObserverDiagnostic(old, epoch: restartedEpoch,
            generation: restarted.current, now: 11, maxAge: 1), .unknown)
        let fresh = ObserverDiagnostic(epoch: restartedEpoch, evidence: try XCTUnwrap(
            captureDiagnostic(generation: { restarted.current },
                snapshot: { simulateSnapshot().observation }, sampledAt: 11)))
        XCTAssertEqual(readObserverDiagnostic(fresh, epoch: restartedEpoch,
            generation: restarted.current, now: 11, maxAge: 1), .uid(501))
    }

    // Test-only seam shared by the native probe and deterministic fault fixtures.
    private enum ProbeFailure: String, Hashable {
        case registration, creation, invalidSource, installation
        case removal, invalidation, notificationCleanup
    }

    private func exerciseCallbackSource<Source>(
        register: () -> Bool,
        clear: () -> Bool,
        create: () -> Source?,
        valid: (Source) -> Bool,
        add: (Source) -> Void,
        contains: (Source) -> Bool,
        run: () -> Void,
        remove: (Source) -> Void,
        invalidate: (Source) -> Void
    ) -> [ProbeFailure] {
        var failures: [ProbeFailure] = []
        // Evaluate the result only after the nested scope's defers have run.
        func probe() {
            defer {
                if !clear() { failures.append(.notificationCleanup) }
            }
            guard register() else {
                failures.append(.registration)
                return
            }
            guard let source = create() else {
                failures.append(.creation)
                return
            }
            defer {
                remove(source)
                if contains(source) { failures.append(.removal) }
                invalidate(source)
                if valid(source) { failures.append(.invalidation) }
            }
            guard valid(source) else {
                failures.append(.invalidSource)
                return
            }
            add(source)
            guard contains(source) else {
                failures.append(.installation)
                return
            }
            run()
        }
        probe()
        return failures
    }

    // Native success control: the exact shared lifecycle uses real public APIs.
    func testConsoleCallbackSourceLifecycle() throws {
        let callback: SCDynamicStoreCallBack = { _, _, _ in }
        let store = try XCTUnwrap(SCDynamicStoreCreate(nil,
            "ChargeGuard.ConsoleCallbackTests" as CFString, callback, nil))
        let key = SCDynamicStoreKeyCreateConsoleUser(nil)
        let loop = CFRunLoopGetCurrent()
        let mode = CFRunLoopMode(rawValue: "ChargeGuard.ConsoleCallbackTests" as CFString)
        let failures = exerciseCallbackSource(
            register: { SCDynamicStoreSetNotificationKeys(store, [key] as CFArray, nil) },
            clear: { SCDynamicStoreSetNotificationKeys(store, [] as CFArray, nil) },
            create: { SCDynamicStoreCreateRunLoopSource(nil, store, 0) },
            valid: { CFRunLoopSourceIsValid($0) },
            add: { CFRunLoopAddSource(loop, $0, mode) },
            contains: { CFRunLoopContainsSource(loop, $0, mode) },
            run: { _ = CFRunLoopRunInMode(mode, 0.01, true) },
            remove: { CFRunLoopRemoveSource(loop, $0, mode) },
            invalidate: { CFRunLoopSourceInvalidate($0) }
        )
        XCTAssertEqual(failures, [])
    }

    private func simulateCallbackSource(_ injected: Set<ProbeFailure>) ->
        (failures: [ProbeFailure], calls: [String]) {
        var calls: [String] = []
        var installed = false
        var isValid = !injected.contains(.invalidSource)
        let failures = exerciseCallbackSource(
            register: { calls.append("register"); return !injected.contains(.registration) },
            clear: { calls.append("clear"); return !injected.contains(.notificationCleanup) },
            create: { () -> Int? in
                calls.append("create")
                return injected.contains(.creation) ? nil : 1
            },
            valid: { _ in calls.append("valid"); return isValid },
            add: { _ in calls.append("add"); installed = !injected.contains(.installation) },
            contains: { _ in calls.append("contains"); return installed },
            run: { calls.append("run") },
            remove: { _ in
                calls.append("remove")
                if !injected.contains(.removal) { installed = false }
            },
            invalidate: { _ in
                calls.append("invalidate")
                if !injected.contains(.invalidation) { isValid = false; installed = false }
            }
        )
        return (failures, calls)
    }

    func testCallbackFixtureSuccessRunsAndCleansUpInOrder() {
        let result = simulateCallbackSource([])
        XCTAssertEqual(result.failures, [])
        XCTAssertEqual(result.calls, ["register", "create", "valid", "add", "contains",
            "run", "remove", "contains", "invalidate", "valid", "clear"])
    }

    func testCallbackFixtureSetupFailuresStopAndCleanUp() {
        let cases: [(ProbeFailure, [String])] = [
            (.registration, ["register", "clear"]),
            (.creation, ["register", "create", "clear"]),
            (.invalidSource, ["register", "create", "valid", "remove", "contains",
                "invalidate", "valid", "clear"]),
            (.installation, ["register", "create", "valid", "add", "contains",
                "remove", "contains", "invalidate", "valid", "clear"])
        ]
        for (failure, expectedCalls) in cases {
            let result = simulateCallbackSource([failure])
            XCTAssertEqual(result.failures, [failure], failure.rawValue)
            XCTAssertEqual(result.calls, expectedCalls, failure.rawValue)
            XCTAssertFalse(result.calls.contains("run"), failure.rawValue)
        }
    }

    func testCallbackFixtureCleanupFailuresAreReportedWithoutSkippingLaterCleanup() {
        let result = simulateCallbackSource([.removal, .invalidation, .notificationCleanup])
        XCTAssertEqual(result.failures, [.removal, .invalidation, .notificationCleanup])
        XCTAssertEqual(result.calls, ["register", "create", "valid", "add", "contains",
            "run", "remove", "contains", "invalidate", "valid", "clear"])
        let early = simulateCallbackSource([.registration, .notificationCleanup])
        XCTAssertEqual(early.failures, [.registration, .notificationCleanup])
        XCTAssertEqual(early.calls, ["register", "clear"])
    }

    func testPublicConsoleObservationAPIIsReadOnly() {
        let before = ProcessInfo.processInfo.systemUptime
        var uid = uid_t.max
        // Do not retain or log the returned user name. Presence alone is
        // not proof of an authenticated or active graphical session.
        let hasConsole = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil
        let after = ProcessInfo.processInfo.systemUptime
        XCTAssertTrue(before.isFinite && after.isFinite)
        XCTAssertTrue(after >= before)
        let observation = classify(hasConsole: hasConsole, uid: uid)
        switch observation {
        case .unknown:
            XCTAssertTrue(!hasConsole || uid == 0 || uid == uid_t.max)
        case .uid(let observed):
            XCTAssertTrue(hasConsole && observed != 0 && observed != uid_t.max)
        }
        // Compile/link the public notification key API without subscribing
        // or changing any system state. No event delivery claim is made.
        let key = SCDynamicStoreKeyCreateConsoleUser(nil)
        XCTAssertNotNil(key)
    }
}
#endif

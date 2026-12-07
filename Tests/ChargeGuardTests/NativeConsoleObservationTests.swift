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

    // R29: register only the public console notification key, with no
    // callback or run loop. Registration is not evidence of event delivery.
    func testConsoleNotificationRegistrationAndCleanup() throws {
        let store = try XCTUnwrap(SCDynamicStoreCreate(nil,
            "ChargeGuard.ConsoleObservationTests" as CFString, nil, nil))
        let key = SCDynamicStoreKeyCreateConsoleUser(nil)
        defer {
            XCTAssertTrue(SCDynamicStoreSetNotificationKeys(store, [] as CFArray, nil))
        }
        guard SCDynamicStoreSetNotificationKeys(store, [key] as CFArray, nil) else {
            XCTFail("Console notification registration failed")
            return
        }
        var uid = uid_t.max
        let present = SCDynamicStoreCopyConsoleUser(store, &uid, nil) != nil
        switch classify(hasConsole: present, uid: uid) {
        case .unknown:
            XCTAssertTrue(!present || uid == 0 || uid == uid_t.max)
        case .uid(let observed):
            XCTAssertTrue(present && observed != 0 && observed != uid_t.max)
        }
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

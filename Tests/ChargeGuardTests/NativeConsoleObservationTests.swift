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

    // R30: exercise callback-capable source lifecycle without generating
    // a system event. No delivery or logout semantics are inferred.
    func testConsoleCallbackSourceLifecycle() throws {
        let callback: SCDynamicStoreCallBack = { _, _, _ in }
        let store = try XCTUnwrap(SCDynamicStoreCreate(nil,
            "ChargeGuard.ConsoleCallbackTests" as CFString, callback, nil))
        let key = SCDynamicStoreKeyCreateConsoleUser(nil)
        defer {
            XCTAssertTrue(SCDynamicStoreSetNotificationKeys(store, [] as CFArray, nil))
        }
        guard SCDynamicStoreSetNotificationKeys(store, [key] as CFArray, nil) else {
            XCTFail("Console notification registration failed")
            return
        }
        let source = try XCTUnwrap(SCDynamicStoreCreateRunLoopSource(nil, store, 0))
        let loop = CFRunLoopGetCurrent()
        let mode = CFRunLoopMode(rawValue: "ChargeGuard.ConsoleCallbackTests" as CFString)
        defer {
            CFRunLoopRemoveSource(loop, source, mode)
            CFRunLoopSourceInvalidate(source)
        }
        guard CFRunLoopSourceIsValid(source) else {
            XCTFail("Console run-loop source is invalid")
            return
        }
        CFRunLoopAddSource(loop, source, mode)
        guard CFRunLoopContainsSource(loop, source, mode) else {
            XCTFail("Console run-loop source was not installed")
            return
        }
        // A bounded run in an isolated mode; no event is required.
        _ = CFRunLoopRunInMode(mode, 0.01, true)
        CFRunLoopRemoveSource(loop, source, mode)
        XCTAssertFalse(CFRunLoopContainsSource(loop, source, mode))
        CFRunLoopSourceInvalidate(source)
        XCTAssertFalse(CFRunLoopSourceIsValid(source))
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

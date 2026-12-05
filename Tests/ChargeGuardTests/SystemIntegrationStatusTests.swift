#if os(macOS)
import XCTest
import ServiceManagement
@testable import ChargeGuardMonitoring

final class SystemIntegrationStatusTests: XCTestCase {
    let context = DevelopmentIntegrationContext(bundleExtension: "app",
        bundleIdentifier: "org.chargeguard.development", packageType: "APPL")

    func testExplicitActionIsRequiredAndNoReadOccursByDefault() {
        var reads = 0
        let result = LoginItemStatusReader.inspect(context: context, explicitUserAction: false) {
            reads += 1
            return .enabled
        }
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(result.observation, .notQueried)
        XCTAssertFalse(result.systemStatusQueried)
        XCTAssertFalse(result.executionAuthorized)
    }
    func testIncorrectBundleMetadataNeverQueries() {
        let cases: [DevelopmentIntegrationContext] = [
            .init(bundleExtension: "", bundleIdentifier: "org.chargeguard.development", packageType: "APPL"),
            .init(bundleExtension: "app", bundleIdentifier: "other", packageType: "APPL"),
            .init(bundleExtension: "app", bundleIdentifier: nil, packageType: "APPL"),
            .init(bundleExtension: "app", bundleIdentifier: "org.chargeguard.development", packageType: nil),
            .init(bundleExtension: "app", bundleIdentifier: "org.chargeguard.development", packageType: "BNDL")
        ]
        for value in cases {
            let result = LoginItemStatusReader.inspect(context: value, explicitUserAction: true) {
                XCTFail("Unexpected system query")
                return .enabled
            }
            XCTAssertEqual(result.observation, .unsupportedContext)
            XCTAssertFalse(result.systemStatusQueried)
            XCTAssertFalse(value.permitsStatusQuery(explicitUserAction: true))
        }
    }
    func testAllKnownSystemStatesRemainObservationsOnly() {
        let states: [(SMAppService.Status, LoginItemObservation)] = [
            (.notRegistered, .notRegistered), (.requiresApproval, .requiresApproval),
            (.enabled, .enabled), (.notFound, .notFound)
        ]
        for (state, expected) in states {
            var reads = 0
            let result = LoginItemStatusReader.inspect(context: context, explicitUserAction: true) {
                reads += 1
                return state
            }
            XCTAssertEqual(reads, 1)
            XCTAssertEqual(result.observation, expected)
            XCTAssertTrue(result.systemStatusQueried)
            XCTAssertFalse(result.registrationAvailable)
            XCTAssertFalse(result.removalAvailable)
            XCTAssertFalse(result.launchVerified)
            XCTAssertFalse(result.executionAuthorized)
        }
    }
    func testSharedPermissionGateDoesNotRequireOrGrantAuthority() {
        XCTAssertTrue(context.permitsStatusQuery(explicitUserAction: true))
        XCTAssertFalse(context.permitsStatusQuery(explicitUserAction: false))
        // A fresh status query replaces the earlier observation; no cached grant.
        let a = LoginItemStatusReader.inspect(context: context, explicitUserAction: true) { .enabled }
        let b = LoginItemStatusReader.inspect(context: context, explicitUserAction: true) { .requiresApproval }
        XCTAssertNotEqual(a, b)
        XCTAssertFalse(a.executionAuthorized)
        XCTAssertFalse(b.executionAuthorized)
    }
}
#endif

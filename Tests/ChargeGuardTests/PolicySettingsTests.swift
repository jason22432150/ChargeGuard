import Foundation
import XCTest
import ChargeGuardCore

final class PolicySettingsTests: XCTestCase {
    func testDefaultIsDisabledAndMaintain() {
        let settings = PolicySettings.defaults()
        XCTAssertFalse(settings.enabled)
        XCTAssertEqual(settings.limits.lower, 25)
        XCTAssertEqual(settings.limits.upper, 80)
        XCTAssertEqual(settings.aboveLimitMode, .maintain)
        XCTAssertEqual(settings.sleepChargingMode, .maintain)
    }

    func testLimitBoundaries() throws {
        XCTAssertEqual(try ChargeLimits(lower: 10, upper: 15).lower, 10)
        XCTAssertEqual(try ChargeLimits(lower: 90, upper: 100).upper, 100)
        XCTAssertNoThrow(try ChargeLimits(lower: 79, upper: 80))
        for (lower, upper, error) in [
            (9, 80, PolicySettingsError.lowerOutOfRange),
            (91, 100, .lowerOutOfRange), (10, 14, .upperOutOfRange),
            (25, 101, .upperOutOfRange), (80, 80, .unorderedLimits),
            (81, 80, .unorderedLimits)
        ] {
            XCTAssertThrowsError(try ChargeLimits(lower: lower, upper: upper)) {
                XCTAssertEqual($0 as? PolicySettingsError, error)
            }
        }
    }

    func testAllLimitPairs() {
        for lower in 9...91 {
            for upper in 14...101 {
                let expected = (10...90).contains(lower) && (15...100).contains(upper) && lower < upper
                XCTAssertEqual((try? ChargeLimits(lower: lower, upper: upper)) != nil, expected)
            }
        }
    }

    func testDecodeCannotBypassValidation() throws {
        let settings = PolicySettings(enabled: true, limits: try ChargeLimits(lower: 30, upper: 85),
                                      aboveLimitMode: .discharge, sleepChargingMode: .inhibitCharging)
        XCTAssertEqual(try JSONDecoder().decode(PolicySettings.self, from: JSONEncoder().encode(settings)), settings)
        for json in [
            #"{"lower":90,"upper":80}"#,
            #"{"lower":9,"upper":80}"#,
            #"{"lower":25,"upper":101}"#,
            #"{"lower":25.5,"upper":80}"#,
            #"{"lower":25}"#
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(ChargeLimits.self, from: Data(json.utf8)))
        }
        XCTAssertThrowsError(try JSONDecoder().decode(PolicySettings.self,
            from: Data(#"{"enabled":true,"limits":{"lower":25,"upper":80},"aboveLimitMode":"unknown","sleepChargingMode":"maintain"}"#.utf8)))
    }
}

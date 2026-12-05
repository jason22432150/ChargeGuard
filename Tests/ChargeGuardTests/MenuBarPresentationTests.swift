import Foundation
import XCTest
import ChargeGuardCore

final class MenuBarPresentationTests: XCTestCase {
    func value(_ soc: Double? = 80, power: PowerSource = .adapter, charging: Bool? = false,
               empty: Int? = nil, full: Int? = nil, presence: BatteryPresence = .present) throws -> ReadOnlyPresentation {
        let s = try ReadOnlyPresentationSession()
        return s.consume(.init(reason: .startup, freshness: .fresh,
            snapshot: .init(sampledAt: Date(timeIntervalSince1970: 0), source: .ioPowerSources,
                presence: presence, powerSource: power, chargePercent: soc, isCharging: charging,
                minutesToEmpty: empty, minutesToFull: full),
            stamp: .init(sessionID: UUID(), generation: 0, sequence: 1, acquiredAt: 0, emittedAt: 0)))
    }
    func testFixedDefaultNeverRepresentsFullCharge() throws {
        let r = MenuBarPresentation.describe(try value(5, charging: true))
        XCTAssertEqual(r.glyph, .fixed)
        XCTAssertNil(r.text)
        XCTAssertEqual(r.indicator, .none)
        XCTAssertEqual(r.tone, .system)
    }
    func testDynamicBucketsAndPercentageFloor() throws {
        for (soc, glyph) in [(0.0, MenuBarGlyph.empty), (13, .quarter), (38, .half),
                             (63, .threeQuarters), (88, .full), (100, .full)] {
            let r = MenuBarPresentation.describe(try value(soc), preferences: .init(mode: .percentage))
            XCTAssertEqual(r.glyph, glyph)
            XCTAssertEqual(r.text, "\(Int(soc))%")
        }
        XCTAssertEqual(MenuBarPresentation.describe(try value(99.9), preferences: .init(mode: .percentage)).text, "99%")
    }
    func testRemainingTimeUsesOnlyMatchingObservedEstimate() throws {
        let prefs = MenuBarPreferences(mode: .remainingTime)
        XCTAssertEqual(MenuBarPresentation.describe(try value(power: .battery, empty: 125), preferences: prefs).text, "2:05")
        XCTAssertEqual(MenuBarPresentation.describe(try value(charging: true, full: 65), preferences: prefs).text, "1:05")
        XCTAssertEqual(MenuBarPresentation.describe(try value(full: 65), preferences: prefs).text, "—")
        XCTAssertEqual(MenuBarPresentation.describe(try value(power: .battery, charging: nil, empty: 20), preferences: prefs).text, "—")
        XCTAssertEqual(MenuBarPresentation.describe(try value(power: .battery, charging: true, empty: 20), preferences: prefs).text, "—")
        XCTAssertEqual(MenuBarPresentation.describe(try value(power: .battery, empty: Int.max), preferences: prefs).text, "—")
        XCTAssertEqual(MenuBarPresentation.describe(try value(power: .battery, empty: 0), preferences: prefs).text, "0:00")
    }
    func testIndicatorRequiresConsistentObservedPower() throws {
        let prefs = MenuBarPreferences(mode: .dynamic)
        XCTAssertEqual(MenuBarPresentation.describe(try value(charging: true), preferences: prefs).indicator, .charging)
        XCTAssertEqual(MenuBarPresentation.describe(try value(), preferences: prefs).indicator, .externalPower)
        XCTAssertEqual(MenuBarPresentation.describe(try value(charging: nil), preferences: prefs).indicator, .none)
        XCTAssertEqual(MenuBarPresentation.describe(try value(power: .battery, charging: true), preferences: prefs).indicator, .none)
        XCTAssertEqual(MenuBarPresentation.describe(try value(charging: true), preferences: .init(mode: .dynamic, powerIndicator: false)).indicator, .none)
    }
    func testColorWarningPrecedesChargingAndMonochromeStaysSystem() throws {
        let prefs = MenuBarPreferences(mode: .dynamic, colored: true)
        XCTAssertEqual(MenuBarPresentation.describe(try value(20, charging: true), preferences: prefs).tone, .warning)
        XCTAssertEqual(MenuBarPresentation.describe(try value(21, charging: true), preferences: prefs).tone, .charging)
        XCTAssertEqual(MenuBarPresentation.describe(try value(21), preferences: prefs).tone, .system)
        XCTAssertEqual(MenuBarPresentation.describe(try value(5, charging: true), preferences: .init(mode: .dynamic)).tone, .system)
    }
    func testUnavailableBatteryAndInvalidSOCDoNotLookEmpty() throws {
        for v in [nil, try value(presence: .absent), try value(.nan)] {
            let r = MenuBarPresentation.describe(v, preferences: .init(mode: .percentage, colored: true))
            XCTAssertEqual(r.glyph, .unknown)
            XCTAssertEqual(r.text, "—")
        }
    }
    func testSleepExpiryAndWakeClearOldEstimateAndIndicator() throws {
        let s = try ReadOnlyPresentationSession()
        let id = UUID(), prefs = MenuBarPreferences(mode: .remainingTime, colored: true)
        func update(_ reason: MonitorReason, _ seq: Int, _ gen: Int, _ now: Double,
                    snapshot: BatterySnapshot?) -> MonitorUpdate {
            .init(reason: reason, freshness: snapshot == nil ? .stale : .fresh, snapshot: snapshot,
                  stamp: .init(sessionID: id, generation: gen, sequence: seq,
                               acquiredAt: reason == .sleep ? nil : now, emittedAt: now))
        }
        let charging = BatterySnapshot(sampledAt: Date(timeIntervalSince1970: 0), source: .ioPowerSources,
            presence: .present, powerSource: .adapter, chargePercent: 50, isCharging: true, minutesToFull: 30)
        let a = s.consume(update(.startup, 1, 0, 0, snapshot: charging))
        XCTAssertEqual(MenuBarPresentation.describe(a, preferences: prefs).text, "0:30")
        let asleep = s.consume(update(.sleep, 2, 1, 1, snapshot: nil))
        let hidden = MenuBarPresentation.describe(asleep, preferences: prefs)
        XCTAssertEqual(hidden.text, "—")
        XCTAssertEqual(hidden.indicator, .none)
        XCTAssertEqual(hidden.tone, .system)
        XCTAssertNil(asleep.minutesToFull)
        let awake = s.consume(update(.wake, 3, 2, 100, snapshot: charging))
        XCTAssertEqual(MenuBarPresentation.describe(awake, preferences: prefs).indicator, .charging)
        let stale = s.presentation(now: 160)
        XCTAssertNil(stale.minutesToFull)
        let r = MenuBarPresentation.describe(stale, preferences: prefs)
        XCTAssertEqual(r.glyph, .unknown)
        XCTAssertEqual(r.text, "—")
        XCTAssertEqual(r.indicator, .none)
        XCTAssertEqual(r.tone, .system)
    }
}

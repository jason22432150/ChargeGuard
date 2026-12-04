import Foundation
import XCTest
import ChargeGuardCore
import ChargeGuardHelperCore
#if os(macOS)
import Darwin

final class SettingsStoreTests: XCTestCase {
    func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func put(_ text: String, in root: URL, name: String = "settings.json") throws {
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    func policy() throws -> PolicySettings {
        .init(enabled: true, limits: try ChargeLimits(lower: 30, upper: 75), aboveLimitMode: .discharge)
    }
    func assertError(_ expected: SettingsStoreError, _ expression: @autoclosure () throws -> Any,
                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), file: file, line: line) {
            XCTAssertEqual($0 as? SettingsStoreError, expected, file: file, line: line)
        }
    }
    func testDefaultAndPersistenceNeverAuthorize() throws {
        let root = try fixture()
        let store = try SettingsStore(directoryURL: root)
        XCTAssertEqual(try store.load().origin, .defaults)
        let saved = try store.save(policy(), expectedRevision: 0)
        XCTAssertEqual(saved.revision, 1)
        let loaded = try SettingsStore(directoryURL: root).load()
        XCTAssertEqual(loaded.origin, .primary)
        XCTAssertEqual(loaded.preferences, try policy())
        XCTAssertFalse(loaded.safePolicy.enabled)
        XCTAssertFalse(loaded.executionAuthorized)
    }
    func testBackupAndRevisionConflict() throws {
        let root = try fixture()
        let store = try SettingsStore(directoryURL: root)
        try store.save(policy(), expectedRevision: 0)
        try store.save(.defaults(), expectedRevision: 1)
        assertError(.revisionConflict, try store.save(.defaults(), expectedRevision: 1))
        let backup = try Data(contentsOf: root.appendingPathComponent("settings.backup.json"))
        XCTAssertEqual(try SettingsSchema.decode(backup).settings.revision, 1)
        XCTAssertEqual(try store.load().revision, 2)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(Set(names), ["settings.json", "settings.backup.json"])
        for name in names {
            let attrs = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(name).path)
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
    }
    func testCorruptionBackupReadOnly() throws {
        let root = try fixture()
        let store = try SettingsStore(directoryURL: root)
        try store.save(policy(), expectedRevision: 0)
        try store.save(.defaults(), expectedRevision: 1)
        try put("broken", in: root)
        let recovery = try store.load()
        XCTAssertEqual(recovery.origin, .backupRecovery)
        XCTAssertEqual(recovery.preferences, try policy())
        XCTAssertFalse(recovery.safePolicy.enabled)
        XCTAssertTrue(recovery.needsRepair)
        assertError(.recoveryRequired, try store.save(.defaults(), expectedRevision: 1))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("settings.json"), encoding: .utf8), "broken")
    }
    func testDamagedAndMissingPrimary() throws {
        let root = try fixture()
        let store = try SettingsStore(directoryURL: root)
        try put("{}", in: root)
        XCTAssertEqual(try store.load().origin, .damaged)
        assertError(.recoveryRequired, try store.save(.defaults(), expectedRevision: 0))
        try FileManager.default.removeItem(at: root.appendingPathComponent("settings.json"))
        try store.save(policy(), expectedRevision: 0)
        try store.save(.defaults(), expectedRevision: 1)
        try FileManager.default.removeItem(at: root.appendingPathComponent("settings.json"))
        XCTAssertEqual(try store.load().origin, .backupRecovery)
    }
    func testLegacyMigrationDisablesPolicyAndPreservesRevision() throws {
        let root = try fixture()
        try put(#"{"schemaVersion":0,"revision":7,"policy":{"enabled":true,"limits":{"lower":30,"upper":75},"aboveLimitMode":"discharge","sleepChargingMode":"maintain"}}"#, in: root)
        let store = try SettingsStore(directoryURL: root)
        let loaded = try store.load()
        XCTAssertEqual(loaded.origin, .migrated)
        XCTAssertEqual(loaded.revision, 7)
        XCTAssertFalse(loaded.preferences.enabled)
        XCTAssertEqual(loaded.preferences.limits.upper, 75)
        XCTAssertEqual(try store.save(loaded.preferences, expectedRevision: 7).revision, 8)
        XCTAssertEqual(try store.load().origin, .primary)
    }
    func testFutureVersionDoesNotFallBackOrOverwrite() throws {
        let root = try fixture()
        let store = try SettingsStore(directoryURL: root)
        try store.save(.defaults(), expectedRevision: 0)
        try store.save(.defaults(), expectedRevision: 1)
        try put(#"{"schemaVersion":99}"#, in: root)
        assertError(.unsupportedVersion, try store.load())
        assertError(.unsupportedVersion, try store.save(.defaults(), expectedRevision: 2))
    }
    func testUnsafeDirectoryAndSymlink() throws {
        let root = try fixture()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        assertError(.unsafeDirectory, try SettingsStore(directoryURL: root))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let link = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        assertError(.unsafeDirectory, try SettingsStore(directoryURL: link))
    }
    func testUnsafeFilePermissionsAndLinks() throws {
        let root = try fixture()
        let store = try SettingsStore(directoryURL: root)
        try store.save(.defaults(), expectedRevision: 0)
        let primary = root.appendingPathComponent("settings.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: primary.path)
        assertError(.unsafeFile, try store.load())
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: primary.path)
        let alias = root.appendingPathComponent("hardlink")
        try FileManager.default.linkItem(at: primary, to: alias)
        assertError(.unsafeFile, try store.load())
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.moveItem(at: primary, to: alias)
        try FileManager.default.createSymbolicLink(at: primary, withDestinationURL: alias)
        assertError(.unsafeFile, try store.save(.defaults(), expectedRevision: 1))
    }
    func testOversizedAndInvalidPolicyFailClosed() throws {
        let root = try fixture()
        let store = try SettingsStore(directoryURL: root)
        try put(String(repeating: "x", count: SettingsSchema.maximumBytes + 1), in: root)
        XCTAssertEqual(try store.load().origin, .damaged)
        try put(#"{"schemaVersion":1,"revision":1,"policy":{"enabled":true,"limits":{"lower":90,"upper":15},"aboveLimitMode":"maintain","sleepChargingMode":"maintain"}}"#, in: root)
        XCTAssertEqual(try store.load().origin, .damaged)
        XCTAssertFalse(try store.load().safePolicy.enabled)
    }
    func testUnsafeBackupCannotBeOverwritten() throws {
        let root = try fixture()
        let store = try SettingsStore(directoryURL: root)
        try store.save(.defaults(), expectedRevision: 0)
        try put("not a backup", in: root, name: "settings.backup.json")
        let backup = root.appendingPathComponent("settings.backup.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: backup.path)
        assertError(.unsafeFile, try store.save(.defaults(), expectedRevision: 1))
        XCTAssertEqual(try store.load().revision, 1)
    }
}
#endif

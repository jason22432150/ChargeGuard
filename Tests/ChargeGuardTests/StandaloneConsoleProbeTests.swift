import Foundation
import XCTest

#if os(macOS)
import CryptoKit
// Compile the separate development-only executable, not a product target.
// CI never executes --observe or changes any user/session state.
final class StandaloneConsoleProbeTests: XCTestCase {
    private func run(_ executable: URL, _ args: [String]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }

    func testStandaloneProbeCompilesAndOfflineSelfTests() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = root.appendingPathComponent("scripts/dev/console-observer.swift")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("console-observer")
        #if arch(arm64)
        let target = "arm64-apple-macosx13.0"
        #elseif arch(x86_64)
        let target = "x86_64-apple-macosx13.0"
        #else
        XCTFail("unsupported test architecture")
        return
        #endif
        let compiled = try run(URL(fileURLWithPath: "/usr/bin/xcrun"),
            ["--sdk", "macosx", "swiftc", "-swift-version", "5", "-target", target,
             source.path, "-o", binary.path])
        XCTAssertEqual(compiled.0, 0, compiled.1)
        guard compiled.0 == 0 else { return }
        // Record exact CI-built bytes, not a signature or a release approval.
        let sourceDigest = SHA256.hash(data: try Data(contentsOf: source))
            .map { String(format: "%02x", $0) }.joined()
        let binaryDigest = SHA256.hash(data: try Data(contentsOf: binary))
            .map { String(format: "%02x", $0) }.joined()
        print("standalone-observer source-sha256=\(sourceDigest) binary-sha256=\(binaryDigest) target=\(target)")
        let result = try run(binary, ["--self-test"])
        XCTAssertEqual(result.0, 0, result.1)
        XCTAssertEqual(result.1.trimmingCharacters(in: .whitespacesAndNewlines), "self-test ok")
        let rejected = try run(binary, ["--invalid", "private-test-marker"])
        XCTAssertEqual(rejected.0, 2)
        XCTAssertFalse(rejected.1.contains("private-test-marker"))
        // Valid syntax with explicitly non-TTY stdin must fail before any
        // native subscription. These are synthetic identifiers, not accounts.
        let nonTTY = try run(binary, ["--observe",
            "a18f7b14-01d0-4e7b-9f65-bb203fce8fe4", "GUI-01", "1"])
        XCTAssertEqual(nonTTY.0, 2)
        XCTAssertEqual(nonTTY.1.trimmingCharacters(in: .whitespacesAndNewlines),
            "invalid arguments or non-foreground/unprivileged context required")
        XCTAssertFalse(nonTTY.1.contains("12345"))
        XCTAssertFalse(nonTTY.1.contains("12346"))
        let legacy = try run(binary, ["--observe",
            "a18f7b14-01d0-4e7b-9f65-bb203fce8fe4", "GUI-01", "12345", "12346", "1"])
        XCTAssertEqual(legacy.0, 2)
        XCTAssertEqual(legacy.1.trimmingCharacters(in: .whitespacesAndNewlines),
            "invalid arguments or non-foreground/unprivileged context required")
        XCTAssertFalse(legacy.1.contains("12345"))
        XCTAssertFalse(legacy.1.contains("12346"))
        let launcher = root.appendingPathComponent("scripts/dev/console-observer-launcher.py")
        let launcherDigest = SHA256.hash(data: try Data(contentsOf: launcher))
            .map { String(format: "%02x", $0) }.joined()
        print("standalone-launcher source-sha256=\(launcherDigest)")
        let launchResult = try run(URL(fileURLWithPath: "/usr/bin/python3"),
            ["-I", "-B", launcher.path, "--self-test", binary.path])
        XCTAssertEqual(launchResult.0, 0, launchResult.1)
        XCTAssertEqual(launchResult.1.trimmingCharacters(in: .whitespacesAndNewlines),
            "launcher self-test ok")
        // A syntactically complete live request must fail before input,
        // build checks or observation when stdin is explicitly non-TTY.
        let fakeDigest = String(repeating: "0", count: 64)
        let deniedLive = try run(URL(fileURLWithPath: "/usr/bin/python3"),
            ["-I", "-B", launcher.path, "--gui01-approved",
             fakeDigest, fakeDigest, fakeDigest])
        XCTAssertEqual(deniedLive.0, 2)
        XCTAssertEqual(deniedLive.1.trimmingCharacters(in: .whitespacesAndNewlines),
            "GUI-01 preflight rejected")
    }
}
#endif

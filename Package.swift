// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ChargeGuard",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ChargeGuardCore", targets: ["ChargeGuardCore"]),
        .library(name: "ChargeGuardMonitoring", targets: ["ChargeGuardMonitoring"]),
        .library(name: "ChargeGuardIPC", targets: ["ChargeGuardIPC"]),
        .library(name: "ChargeGuardHelperCore", targets: ["ChargeGuardHelperCore"]),
        .executable(name: "chargeguard-cli", targets: ["ChargeGuardCLI"])
    ],
    targets: [
        .target(name: "ChargeGuardCore"),
        .target(name: "ChargeGuardMonitoring", dependencies: ["ChargeGuardCore"]),
        .target(name: "ChargeGuardIPC", dependencies: ["ChargeGuardCore"]),
        .target(name: "ChargeGuardHelperCore", dependencies: ["ChargeGuardCore", "ChargeGuardIPC", "ChargeGuardMonitoring"]),
        .executableTarget(name: "ChargeGuardCLI", dependencies: ["ChargeGuardCore", "ChargeGuardMonitoring"]),
        .testTarget(name: "ChargeGuardTests", dependencies: ["ChargeGuardCore", "ChargeGuardMonitoring", "ChargeGuardIPC", "ChargeGuardHelperCore"])
    ]
)

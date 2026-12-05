// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ChargeGuard",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ChargeGuardCore", targets: ["ChargeGuardCore"]),
        .library(name: "ChargeGuardMonitoring", targets: ["ChargeGuardMonitoring"]),
        .library(name: "ChargeGuardHardware", targets: ["ChargeGuardHardware"]),
        .library(name: "ChargeGuardIPC", targets: ["ChargeGuardIPC"]),
        .library(name: "ChargeGuardHelperCore", targets: ["ChargeGuardHelperCore"]),
        .library(name: "ChargeGuardXPC", targets: ["ChargeGuardXPC"]),
        .executable(name: "chargeguard-cli", targets: ["ChargeGuardCLI"]),
        .executable(name: "chargeguard-app", targets: ["ChargeGuardApp"])
    ],
    targets: [
        .target(name: "ChargeGuardCore"),
        .target(name: "ChargeGuardMonitoring", dependencies: ["ChargeGuardCore"]),
        .target(name: "ChargeGuardHardware", dependencies: ["ChargeGuardCore", "ChargeGuardMonitoring"]),
        .target(name: "ChargeGuardIPC", dependencies: ["ChargeGuardCore"]),
        .target(name: "ChargeGuardHelperCore", dependencies: ["ChargeGuardCore", "ChargeGuardIPC", "ChargeGuardMonitoring", "ChargeGuardHardware"]),
        .target(name: "ChargeGuardXPC", dependencies: ["ChargeGuardIPC", "ChargeGuardHelperCore"]),
        .executableTarget(name: "ChargeGuardCLI", dependencies: ["ChargeGuardCore", "ChargeGuardMonitoring", "ChargeGuardHardware"]),
        .executableTarget(name: "ChargeGuardApp", dependencies: ["ChargeGuardCore", "ChargeGuardMonitoring"]),
        .testTarget(name: "ChargeGuardTests", dependencies: ["ChargeGuardHardware", "ChargeGuardCore", "ChargeGuardMonitoring", "ChargeGuardIPC", "ChargeGuardHelperCore", "ChargeGuardXPC"])
    ]
)

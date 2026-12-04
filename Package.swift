// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ChargeGuard",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ChargeGuardCore", targets: ["ChargeGuardCore"]),
        .library(name: "ChargeGuardMonitoring", targets: ["ChargeGuardMonitoring"]),
        .executable(name: "chargeguard-cli", targets: ["ChargeGuardCLI"])
    ],
    targets: [
        .target(name: "ChargeGuardCore"),
        .target(name: "ChargeGuardMonitoring", dependencies: ["ChargeGuardCore"]),
        .executableTarget(name: "ChargeGuardCLI", dependencies: ["ChargeGuardCore", "ChargeGuardMonitoring"]),
        .testTarget(name: "ChargeGuardTests", dependencies: ["ChargeGuardCore", "ChargeGuardMonitoring"])
    ]
)

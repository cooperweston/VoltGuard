// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoltGuard",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "VoltGuardCore", targets: ["VoltGuardCore"]),
        .executable(name: "voltguardd", targets: ["VoltGuardDaemon"]),
        .executable(name: "voltguard", targets: ["VoltGuardCLI"]),
        .executable(name: "VoltGuardApp", targets: ["VoltGuardApp"]),
    ],
    targets: [
        .target(
            name: "CVoltGuardAtomics",
            publicHeadersPath: "include"
        ),
        .target(
            name: "CPowerUIBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Foundation"),
            ]
        ),
        .target(
            name: "VoltGuardCore",
            dependencies: ["CVoltGuardAtomics", "CPowerUIBridge"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation"),
            ]
        ),
        .executableTarget(
            name: "VoltGuardDaemon",
            dependencies: ["VoltGuardCore"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation"),
            ]
        ),
        .executableTarget(
            name: "VoltGuardCLI",
            dependencies: ["VoltGuardCore"]
        ),
        .executableTarget(
            name: "VoltGuardApp",
            dependencies: ["VoltGuardCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications"),
            ]
        ),
        .testTarget(
            name: "VoltGuardCoreTests",
            dependencies: ["VoltGuardCore"]
        ),
    ]
)

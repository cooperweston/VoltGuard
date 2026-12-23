// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoltGuard",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "VoltGuardCore", targets: ["VoltGuardCore"]),
        .library(name: "VoltGuardDaemonKit", targets: ["VoltGuardDaemonKit"]),
        .executable(name: "voltguardd", targets: ["VoltGuardDaemon"]),
        .executable(name: "voltguard", targets: ["VoltGuardCLI"]),
        .executable(name: "VoltGuardApp", targets: ["VoltGuardApp"]),
    ],
    targets: [
        .target(
            name: "CPowerUIBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Foundation"),
            ]
        ),
        .target(
            name: "VoltGuardCore",
            dependencies: ["CPowerUIBridge"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation"),
                .linkedFramework("Security"),
            ]
        ),
        .target(
            name: "VoltGuardDaemonKit",
            dependencies: ["VoltGuardCore"],
            path: "Sources/VoltGuardDaemonKit",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation"),
            ]
        ),
        .executableTarget(
            name: "VoltGuardDaemon",
            dependencies: ["VoltGuardCore", "VoltGuardDaemonKit"],
            path: "Sources/VoltGuardDaemon",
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
        .testTarget(
            name: "VoltGuardDaemonTests",
            dependencies: ["VoltGuardCore", "VoltGuardDaemonKit"]
        ),
    ]
)

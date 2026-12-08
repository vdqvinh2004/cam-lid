// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CamLidCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CamLidCore", targets: ["CamLidCore"]),
        .library(name: "CamLidCLI", targets: ["CamLidCLI"]),
        .library(name: "CamLidApp", targets: ["CamLidApp"]),
        .executable(name: "camlid", targets: ["camlid"]),
    ],
    dependencies: [
        .package(path: "../CamLidPowerWire"),
        .package(path: "../CamLidSensors"),
        // The Cam Group package shared with cam-face: design components, language switch, About, GitHub updates.
        .package(url: "https://github.com/vdqvinh2004/cam-kit", exact: "0.1.0"),
    ],
    targets: [
        .target(
            name: "CamLidCore",
            dependencies: [.product(name: "CamLidPowerWire", package: "CamLidPowerWire")],
            path: "Sources/CamLidCore"
        ),
        .target(
            name: "CamLidCLI",
            dependencies: ["CamLidCore"],
            path: "Sources/CamLidCLI"
        ),
        .target(
            name: "CamLidApp",
            dependencies: ["CamLidCore", "CamLidCLI", .product(name: "CamLidPowerWire", package: "CamLidPowerWire"),
                           .product(name: "CamLidSensors", package: "CamLidSensors"),
                           .product(name: "CamKit", package: "cam-kit")],
            path: "Sources/CamLidApp",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "camlid",
            dependencies: ["CamLidCLI"],
            path: "Sources/camlid"
        ),
        .testTarget(
            name: "CamLidCoreTests",
            dependencies: ["CamLidCore"],
            path: "Tests/CamLidCoreTests"
        ),
        .testTarget(
            name: "CamLidCLITests",
            dependencies: ["CamLidCLI", "CamLidCore"],
            path: "Tests/CamLidCLITests"
        ),
        .testTarget(
            name: "CamLidAppTests",
            dependencies: ["CamLidApp", .product(name: "CamLidSensors", package: "CamLidSensors"),
                           .product(name: "CamKit", package: "cam-kit")],
            path: "Tests/CamLidAppTests"
        ),
    ]
)

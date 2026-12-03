// swift-tools-version: 6.0
import PackageDescription

/// Read-only heat sensors shared by the app and the root helper (spec 034 D6), so both read the battery the same way.
/// No writes and no privileges; every failure reads as nil.
let package = Package(
    name: "CamLidSensors",
    platforms: [.macOS(.v14)],
    products: [.library(name: "CamLidSensors", targets: ["CamLidSensors"])],
    targets: [.target(name: "CamLidSensors")]
)

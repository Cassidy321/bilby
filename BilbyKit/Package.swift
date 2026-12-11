// swift-tools-version: 6.0
import PackageDescription

let swiftSettings: [SwiftSetting] = [.enableUpcomingFeature("MemberImportVisibility")]

let package = Package(
    name: "BilbyKit",
    defaultLocalization: "en",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "BilbyUI", targets: ["BilbyUI"]),
        .library(name: "BilbyCore", targets: ["BilbyCore"]),
        .library(name: "BilbyStorage", targets: ["BilbyStorage"]),
    ],
    targets: [
        .target(name: "BilbyUI", resources: [.process("Resources")], swiftSettings: swiftSettings),
        .target(name: "BilbyCore", swiftSettings: swiftSettings),
        .target(name: "BilbyStorage", dependencies: ["BilbyCore"], swiftSettings: swiftSettings),
        .testTarget(name: "BilbyUITests", dependencies: ["BilbyUI"]),
        .testTarget(name: "BilbyCoreTests", dependencies: ["BilbyCore"]),
        .testTarget(name: "BilbyStorageTests", dependencies: ["BilbyStorage"]),
    ]
)

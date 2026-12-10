// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BilbyKit",
    defaultLocalization: "en",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "BilbyUI", targets: ["BilbyUI"])
    ],
    targets: [
        .target(
            name: "BilbyUI",
            resources: [.process("Resources")],
            swiftSettings: [.enableUpcomingFeature("MemberImportVisibility")]
        ),
        .testTarget(name: "BilbyUITests", dependencies: ["BilbyUI"]),
    ]
)

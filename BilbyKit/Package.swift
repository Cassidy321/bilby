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
        .library(name: "BilbyEngines", targets: ["BilbyEngines"]),
        .executable(name: "bilby-record", targets: ["bilby-record"]),
    ],
    targets: [
        .target(
            name: "BilbyUI",
            dependencies: ["BilbyAudio", "BilbyCore", "BilbyStorage", "BilbyEngines"],
            resources: [.process("Resources"), .copy("Licenses")],
            swiftSettings: swiftSettings
        ),
        .target(name: "BilbyCore", swiftSettings: swiftSettings),
        .target(name: "BilbyStorage", dependencies: ["BilbyCore"], swiftSettings: swiftSettings),
        .target(name: "BilbyRing"),
        .target(
            name: "BilbyAudio", dependencies: ["BilbyCore", "BilbyStorage", "BilbyRing"], swiftSettings: swiftSettings),
        .executableTarget(
            name: "bilby-record",
            dependencies: ["BilbyAudio", "BilbyCore", "BilbyStorage"],
            exclude: ["Info.plist"],
            swiftSettings: swiftSettings,
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker",
                    "\(Context.packageDirectory)/Sources/bilby-record/Info.plist",
                ])
            ]
        ),
        .executableTarget(
            name: "CrashWriter", dependencies: ["BilbyAudio"], path: "Tests/CrashWriter", swiftSettings: swiftSettings),
        .target(name: "BilbyTestSupport", swiftSettings: swiftSettings),
        .target(
            name: "BilbyEngines",
            dependencies: ["BilbyCore", "BilbyStorage"],
            resources: [.process("Resources")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "BilbyUITests",
            dependencies: ["BilbyUI", "BilbyAudio", "BilbyStorage", "BilbyEngines", "BilbyTestSupport"]),
        .testTarget(name: "BilbyCoreTests", dependencies: ["BilbyCore"]),
        .testTarget(
            name: "BilbyStorageTests", dependencies: ["BilbyAudio", "BilbyCore", "BilbyStorage", "BilbyTestSupport"]),
        .testTarget(
            name: "BilbyAudioTests",
            dependencies: ["BilbyAudio", "BilbyCore", "BilbyStorage", "BilbyRing", "BilbyTestSupport", "CrashWriter"]),
        .testTarget(name: "BilbyTestSupportTests", dependencies: ["BilbyTestSupport"]),
        .testTarget(
            name: "BilbyEnginesTests", dependencies: ["BilbyEngines", "BilbyTestSupport"],
            resources: [.copy("Fixtures")]),
    ]
)

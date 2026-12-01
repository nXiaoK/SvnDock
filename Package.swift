// swift-tools-version: 6.0

import PackageDescription

let strict: [SwiftSetting] = [.unsafeFlags(["-strict-concurrency=complete", "-warnings-as-errors"])]

let package = Package(
    name: "SvnDock",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CompareKit", targets: ["CompareKit"]),
        .library(name: "SvnKit", targets: ["SvnKit"]),
        .library(name: "SvnDockShared", targets: ["SvnDockShared"]),
        .library(name: "SvnDockFinderSupport", targets: ["SvnDockFinderSupport"]),
        .library(name: "SvnDockUI", targets: ["SvnDockUI"])
    ],
    targets: [
        .target(name: "CompareKit", swiftSettings: strict),
        .target(name: "SvnKit", swiftSettings: strict),
        .target(name: "SvnDockShared", swiftSettings: strict),
        .target(name: "SvnDockFinderSupport", dependencies: ["SvnDockShared"], swiftSettings: strict),
        .target(name: "SvnDockFeatures", dependencies: ["SvnKit", "CompareKit", "SvnDockShared"], swiftSettings: strict),
        .target(name: "SvnDockUI", dependencies: ["SvnDockFeatures", "CompareKit"], swiftSettings: strict),
        .target(name: "TestSupport", dependencies: ["SvnKit", "SvnDockShared"],
                path: "Tests/TestSupport", swiftSettings: strict),
        .testTarget(name: "CompareKitTests", dependencies: ["CompareKit", "TestSupport"], swiftSettings: strict),
        .testTarget(name: "SvnKitTests", dependencies: ["SvnKit", "SvnDockShared", "TestSupport"],
                    swiftSettings: strict),
        .testTarget(name: "SvnDockSharedTests", dependencies: ["SvnDockShared", "TestSupport"], swiftSettings: strict),
        .testTarget(name: "SvnDockFinderSupportTests", dependencies: ["SvnDockFinderSupport", "SvnDockShared", "TestSupport"],
                    swiftSettings: strict),
        .testTarget(name: "SvnDockFeaturesTests", dependencies: ["SvnDockFeatures", "SvnDockShared", "SvnKit", "CompareKit", "TestSupport"],
                    swiftSettings: strict),
        .testTarget(name: "SvnDockUITests", dependencies: ["SvnDockUI", "SvnDockFeatures", "SvnDockShared",
                                                         "SvnDockFinderSupport", "SvnKit", "CompareKit", "TestSupport"],
                    swiftSettings: strict)
    ],
    swiftLanguageModes: [.v6]
)

// swift-tools-version: 6.0

import PackageDescription

let strict: [SwiftSetting] = [.unsafeFlags(["-strict-concurrency=complete", "-warnings-as-errors"])]

let package = Package(
    name: "SvnDock",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SvnKit", targets: ["SvnKit"])],
    targets: [
        .target(name: "SvnKit", swiftSettings: strict),
        .testTarget(name: "SvnKitTests", dependencies: ["SvnKit"], swiftSettings: strict)
    ],
    swiftLanguageModes: [.v6]
)

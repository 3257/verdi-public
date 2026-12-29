// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "SessionReplayKit",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
        .watchOS(.v10),
        .tvOS(.v17),
        .visionOS(.v1)
    ],
    products: [
        .library(
            name: "SessionReplayKit",
            targets: ["SessionReplayKit"]
        ),
    ],
    targets: [
        .target(
            name: "SessionReplayKit",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "SessionReplayKitTests",
            dependencies: ["SessionReplayKit"]
        ),
    ]
)

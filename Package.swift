// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "BarSignal",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "BarSignal", targets: ["BarSignal"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.8.0")
    ],
    targets: [
        .executableTarget(
            name: "BarSignal",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources",
            exclude: ["Info.plist"],
            resources: [
                .process("Assets.xcassets")
            ]
        ),
        .testTarget(
            name: "BarSignalTests",
            dependencies: ["BarSignal"],
            path: "Tests/BarSignalTests"
        ),
    ]
)

// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "Zipic",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "TuyaCore", targets: ["TuyaCore"]),
        .executable(name: "Zipic", targets: ["Zipic"])
    ],
    targets: [
        .target(
            name: "TuyaCore",
            path: "Sources/TuyaCore",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "Zipic",
            dependencies: ["TuyaCore"],
            path: "Sources/Zipic"
        ),
        .testTarget(
            name: "ZipicTests",
            dependencies: ["TuyaCore"],
            path: "Tests/ZipicTests"
        ),
        .testTarget(
            name: "ZipicAppTests",
            dependencies: ["Zipic", "TuyaCore"],
            path: "Tests/ZipicAppTests"
        )
    ],
    swiftLanguageModes: [.v6]
)

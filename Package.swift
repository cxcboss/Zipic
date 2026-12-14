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
        .executable(name: "Zipic", targets: ["Zipic"]),
        .executable(name: "ZipicQuick", targets: ["ZipicQuick"]),
        .executable(name: "ZipicFinder", targets: ["ZipicFinder"])
    ],
    targets: [
        .target(name: "ZipicWebP"),
        .target(
            name: "TuyaCore",
            dependencies: ["ZipicWebP"],
            path: "Sources/TuyaCore",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "Zipic",
            dependencies: ["TuyaCore"],
            path: "Sources/Zipic"
        ),
        .executableTarget(name: "ZipicQuick", dependencies: ["TuyaCore"]),
        .executableTarget(name: "ZipicFinder", dependencies: ["TuyaCore"], linkerSettings: [
            .linkedFramework("FinderSync"),
            .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain",
                          "-Xlinker", "-u", "-Xlinker", "_OBJC_CLASS_$_ZipicFinderExtension"])
        ]),
        .testTarget(name: "ZipicQuickTests", dependencies: ["ZipicQuick", "TuyaCore"]),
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

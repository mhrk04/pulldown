// swift-tools-version:6.0
import PackageDescription

let testingPluginFlags: [SwiftSetting] = [
    .unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])
]

let package = Package(
    name: "Pulldown",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PulldownCore", targets: ["PulldownCore"]),
        .library(name: "PulldownDevice", targets: ["PulldownDevice"]),
        .executable(name: "Pulldown", targets: ["Pulldown"]),
    ],
    targets: [
        .target(
            name: "PulldownCore",
            path: "Sources/PulldownCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "PulldownDevice",
            dependencies: ["PulldownCore"],
            path: "Sources/PulldownDevice"
        ),
        .target(
            name: "PulldownAppCore",
            dependencies: ["PulldownCore", "PulldownDevice"],
            path: "Sources/PulldownAppCore"
        ),
        .executableTarget(
            name: "Pulldown",
            dependencies: ["PulldownAppCore", "PulldownCore", "PulldownDevice"],
            path: "Sources/PulldownApp"
        ),
        .testTarget(
            name: "PulldownCoreTests",
            dependencies: ["PulldownCore"],
            path: "Tests/PulldownCoreTests",
            swiftSettings: testingPluginFlags
        ),
        .testTarget(
            name: "PulldownDeviceTests",
            dependencies: ["PulldownDevice", "PulldownCore"],
            path: "Tests/PulldownDeviceTests",
            swiftSettings: testingPluginFlags
        ),
        .testTarget(
            name: "PulldownAppCoreTests",
            dependencies: ["PulldownAppCore", "PulldownCore", "PulldownDevice"],
            path: "Tests/PulldownAppCoreTests",
            swiftSettings: testingPluginFlags
        ),
    ],
    swiftLanguageModes: [.v6]
)

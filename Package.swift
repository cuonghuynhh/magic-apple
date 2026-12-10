// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MagicApple",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "PrivateBridge",
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        .target(
            name: "MagicCore"
        ),
        .executableTarget(
            name: "MagicApple",
            dependencies: ["MagicCore", "PrivateBridge"],
            linkerSettings: [.linkedFramework("IOBluetooth"), .linkedFramework("Carbon")]
        ),
        .executableTarget(
            name: "MagicFanHelper",
            dependencies: ["MagicCore", "PrivateBridge"]
        ),
        .testTarget(
            name: "MagicCoreTests",
            dependencies: ["MagicCore"],
            swiftSettings: [.unsafeFlags(["-F", "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"])],
            linkerSettings: [.unsafeFlags(["-F", "/Library/Developer/CommandLineTools/Library/Developer/Frameworks", "-Xlinker", "-rpath", "-Xlinker", "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"])]
        ),
    ],
    swiftLanguageModes: [.v5]
)

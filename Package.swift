// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Berry",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "Berry", targets: ["Berry"]),
        .executable(name: "berryctl", targets: ["berryctl"]),
    ],
    targets: [
        .target(
            name: "BerryCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Berry",
            dependencies: ["BerryCore"],
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .executableTarget(
            name: "berryctl",
            dependencies: ["BerryCore"]
        ),
        .testTarget(
            name: "BerryCoreTests",
            dependencies: ["BerryCore"]
        ),
    ],
    swiftLanguageModes: [.v5]
)

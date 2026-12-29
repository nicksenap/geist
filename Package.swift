// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "geist",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "geist", targets: ["geist"]),
        .library(name: "GeistCore", targets: ["GeistCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(
            name: "GeistCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "geist",
            dependencies: [
                "GeistCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "GeistCoreTests", dependencies: ["GeistCore"]),
    ],
    swiftLanguageVersions: [.v5]
)

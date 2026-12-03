// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LaerCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "LaerCore", targets: ["LaerCore"]),
        .library(name: "LaerFixtures", targets: ["LaerFixtures"]),
    ],
    targets: [
        .target(name: "LaerCore"),
        .target(name: "LaerFixtures", dependencies: ["LaerCore"]),
        .testTarget(name: "LaerCoreTests", dependencies: ["LaerCore", "LaerFixtures"]),
    ]
)

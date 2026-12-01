// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Hardcover",
    platforms: [.macOS(.v13), .iOS(.v16), .tvOS(.v16), .watchOS(.v9), .visionOS(.v1)],
    products: [
        .library(name: "Hardcover", targets: ["Hardcover"]),
    ],
    targets: [
        .target(name: "Hardcover"),
        .executableTarget(name: "QuickStart", dependencies: ["Hardcover"], path: "Examples/QuickStart"),
        .testTarget(name: "HardcoverTests", dependencies: ["Hardcover"], exclude: ["shapes.json"]),
        .testTarget(name: "HardcoverLiveTests", dependencies: ["Hardcover"]),
    ]
)

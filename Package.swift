// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "InkRelay",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MantaKit", targets: ["MantaKit"]),
        .executable(name: "InkRelay", targets: ["InkRelay"]),
    ],
    targets: [
        .target(name: "MantaKit"),
        .executableTarget(name: "InkRelay", dependencies: ["MantaKit"]),
        .testTarget(name: "MantaKitTests", dependencies: ["MantaKit", "InkRelay"]),
    ]
)

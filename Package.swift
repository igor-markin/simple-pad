// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SimplePad",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "SimplePadCore"),
        .executableTarget(name: "SimplePad", dependencies: ["SimplePadCore"]),
        .testTarget(name: "SimplePadCoreTests", dependencies: ["SimplePadCore"]),
        .testTarget(name: "SimplePadTests", dependencies: ["SimplePad", "SimplePadCore"]),
    ]
)

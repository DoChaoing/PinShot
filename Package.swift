// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PinShot",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PinShotKit", linkerSettings: [.linkedFramework("Carbon")]),
        .executableTarget(name: "PinShot", dependencies: ["PinShotKit"]),
        .executableTarget(name: "PinShotChecks", dependencies: ["PinShotKit"]),
    ]
)

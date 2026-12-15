// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "KerbSwitch",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "KerbSwitchCore"),
        .executableTarget(name: "KerbSwitch", dependencies: ["KerbSwitchCore"]),
        .testTarget(name: "KerbSwitchCoreTests", dependencies: ["KerbSwitchCore"]),
    ]
)

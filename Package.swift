// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Quackless",
    platforms: [.macOS("14.2")],
    targets: [
        .target(name: "QuacklessCore"),
        .executableTarget(name: "Quackless", dependencies: ["QuacklessCore"]),
        // Installed as `quackless`. Built under another name because the disk ignores case.
        .executableTarget(name: "quackless-cli", dependencies: ["QuacklessCore"], path: "Sources/CLI"),
        .testTarget(name: "QuacklessCoreTests", dependencies: ["QuacklessCore"]),
    ]
)

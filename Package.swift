// swift-tools-version:5.9
import Foundation
import PackageDescription

let enableSparkle = ProcessInfo.processInfo.environment["QUACKLESS_DISABLE_SPARKLE"] != "1"

var dependencies: [Package.Dependency] = []
var appDependencies: [Target.Dependency] = ["QuacklessCore"]
if enableSparkle {
    dependencies.append(.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.2"))
    appDependencies.append(.product(name: "Sparkle", package: "Sparkle"))
}

let package = Package(
    name: "Quackless",
    platforms: [.macOS("14.2")],
    dependencies: dependencies,
    targets: [
        .target(name: "QuacklessCore"),
        .executableTarget(name: "Quackless", dependencies: appDependencies),
        // Installed as `quackless`. Built under another name because the disk ignores case.
        .executableTarget(name: "quackless-cli", dependencies: ["QuacklessCore"], path: "Sources/CLI"),
        .testTarget(name: "QuacklessCoreTests", dependencies: ["QuacklessCore"]),
    ]
)

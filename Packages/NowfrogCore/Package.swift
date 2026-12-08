// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NowfrogCore",
    platforms: [.iOS("26.0"), .macOS("15.0")],
    products: [.library(name: "NowfrogCore", targets: ["NowfrogCore"])],
    targets: [
        .target(name: "NowfrogCore"),
        .testTarget(name: "NowfrogCoreTests", dependencies: ["NowfrogCore"]),
    ]
)

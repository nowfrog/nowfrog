// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NowfrogCore",
    platforms: [.iOS("26.0"), .macOS("15.0")],
    products: [.library(name: "NowfrogCore", targets: ["NowfrogCore"])],
    targets: [
        // SQLite amalgamation (public domain), vendored so the Music SQL is tested on every platform.
        .target(
            name: "CSQLite",
            cSettings: [
                .define("SQLITE_THREADSAFE", to: "2"),
                .define("SQLITE_DEFAULT_FOREIGN_KEYS", to: "1"),
                .define("SQLITE_OMIT_LOAD_EXTENSION"),
                .define("SQLITE_DQS", to: "0"),
            ]
        ),
        .target(name: "NowfrogCore", dependencies: ["CSQLite"]),
        .testTarget(name: "NowfrogCoreTests", dependencies: ["NowfrogCore"]),
    ]
)

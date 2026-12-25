// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Bellboard",
    platforms: [.macOS(.v26)],
    targets: [
        // The Rust engine's four C functions. Build ../engine first; tools/bundle.sh does.
        .target(name: "CEngine"),
        // The pixel buddies. Nothing else in it.
        .target(name: "Buddies"),
        // Claude's own terminal screen: drawing it, and turning keys and mouse into commands.
        .target(name: "Screen"),
        // What the window knows and how it looks. Runs without the engine, so it can be tested and pictured.
        .target(name: "Board", dependencies: ["Buddies", "Screen"]),
        .executableTarget(
            name: "Bellboard", dependencies: ["Board", "CEngine"],
            linkerSettings: [.unsafeFlags(["-L../engine/target/release", "-lbellboard_engine"])]),
        .testTarget(name: "BuddiesTests", dependencies: ["Buddies"], exclude: ["Poses"]),
        .testTarget(name: "ScreenTests", dependencies: ["Screen"]),
        .testTarget(name: "BoardTests", dependencies: ["Board"]),
    ],
    swiftLanguageModes: [.v6]
)

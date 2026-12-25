// swift-tools-version: 6.2
import PackageDescription

// The film: plays a script in the real window and records it. Run film.sh, which copies the app's own sources in first.
let package = Package(
    name: "Film",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "Buddies"),
        .target(name: "Screen"),
        .target(name: "Board", dependencies: ["Buddies", "Screen"]),
        .executableTarget(name: "Film", dependencies: ["Board", "Buddies", "Screen"]),
    ],
    swiftLanguageModes: [.v6]
)

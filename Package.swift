// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "OpenMagic",
    platforms: [.macOS(.v14)],
    targets: [
        // Everything that decides and does: risk check, sandbox, agent loop, model connections.
        .target(name: "CSandbox"),
        .target(name: "MagicCore", dependencies: ["CSandbox"]),
        // The menu-bar app: panel, settings, Finder.
        .executableTarget(name: "OpenMagic", dependencies: ["MagicCore"]),
        // Developer tool: runs one task from Terminal with preset answers. Not part of the app.
        .executableTarget(name: "magic-cli", dependencies: ["MagicCore"]),
        // Shared by both test targets: throwaway folders, a pretend model server.
        .target(name: "TestSupport", path: "Tests/TestSupport"),
        .testTarget(name: "MagicCoreTests", dependencies: ["MagicCore", "TestSupport"]),
        .testTarget(name: "OpenMagicTests", dependencies: ["OpenMagic", "MagicCore", "TestSupport"]),
    ]
)

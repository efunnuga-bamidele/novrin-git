// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "novrin-git",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../novrin-kit")],
    targets: [
        // Fast also in a debug build: 100,000 commits are read and laid out
        .target(name: "GitCore", dependencies: [.product(name: "NovrinKit", package: "novrin-kit")], swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .executableTarget(name: "NovrinGit", dependencies: [
            "GitCore", .product(name: "NovrinKit", package: "novrin-kit"), .product(name: "NovrinUI", package: "novrin-kit"),
        ]),
        .testTarget(name: "GitCoreTests", dependencies: ["GitCore"]),
        .testTarget(name: "NovrinGitTests", dependencies: ["NovrinGit", "GitCore"]),
    ],
    swiftLanguageModes: [.v6]
)

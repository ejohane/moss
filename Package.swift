// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Moss",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MossCore", targets: ["MossCore"]),
        .executable(name: "moss", targets: ["MossCLI"]),
        .executable(name: "MossApp", targets: ["MossApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
    ],
    targets: [
        .target(
            name: "MossCore",
            path: "Sources/MossCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "MossCLI",
            dependencies: ["MossCore"],
            path: "Sources/MossCLI"
        ),
        .executableTarget(
            name: "MossApp",
            dependencies: [
                "MossCore",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/MossApp",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(
            name: "MossCoreTests",
            dependencies: ["MossCore"],
            path: "Tests/MossCoreTests"
        ),
    ]
)

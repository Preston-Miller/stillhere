// swift-tools-version: 6.2
// The iPhone app's on-device AI: library search and chat, the phone's version of apps/desktop/server.
// Builds for macOS too, so `swift run ai-check` and `map-check` can test it on a Mac (see README.md).

import PackageDescription

let package = Package(
    name: "StillhereAI",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "StillhereAI", targets: ["StillhereAI"])
    ],
    dependencies: [
        // Traits off: the FoundationModels adapter isn't needed.
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", .upToNextMinor(from: "3.33.0"), traits: []),
        .package(url: "https://github.com/huggingface/swift-transformers", .upToNextMinor(from: "1.4.0")),
    ],
    targets: [
        .target(
            name: "StillhereAI",
            dependencies: [
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXEmbedders", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ]),
        .executableTarget(
            name: "ai-check",
            dependencies: ["StillhereAI"]),
        .executableTarget(
            name: "map-check",
            dependencies: ["StillhereAI"]),
    ]
)

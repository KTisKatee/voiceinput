// swift-tools-version:6.0
import PackageDescription

// Speech recognition runs in-process on MLX Swift (mlx-audio-swift's Qwen3-ASR).
// The app does not use the Metal kernels SwiftPM compiles into a resource bundle:
// the build scripts put an mlx.metallib compiled from the same mlx-swift sources
// into it (see native/tools/build_metallib.sh).
let package = Package(
    name: "VoiceInput",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/Blaizzy/mlx-audio-swift.git", exact: "0.2.2"),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.33.0"),
    ],
    targets: [
        .target(
            name: "VoiceInputASR",
            dependencies: [
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
                .product(name: "MLX", package: "mlx-swift"),
            ],
            path: "Sources/VoiceInputASR",
            swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "VoiceInput",
            dependencies: ["VoiceInputASR"],
            path: "Sources/VoiceInput",
            swiftSettings: [.swiftLanguageMode(.v5)]),
        // Command-line transcription of WAV files, for tests and benchmarks.
        .executableTarget(
            name: "vi-transcribe",
            dependencies: ["VoiceInputASR"],
            path: "Sources/vi-transcribe",
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)

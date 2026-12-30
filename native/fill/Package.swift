// swift-tools-version: 6.0
// safelight-fill: runs FLUX.2 klein 4B for the Repair tool. See docs/image-pipeline.md, "Repairs".
import PackageDescription

let package = Package(
    name: "safelight-fill",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Pinned: the model's code (MIT) and Apple's MLX under it (MIT).
        .package(url: "https://github.com/VincentGourbin/flux-2-swift-mlx", revision: "c67e1e811187f50469aa8763d1406c51585b63c5"),
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.33.0"),
    ],
    targets: [
        .executableTarget(
            name: "safelight-fill",
            dependencies: [
                .product(name: "Flux2Core", package: "flux-2-swift-mlx"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)

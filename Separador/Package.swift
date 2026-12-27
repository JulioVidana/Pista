// swift-tools-version: 5.9
import PackageDescription

// Va aparte de la app para que compilar y probar la app no obligue a compilar MLX.
let package = Package(
    name: "Separador",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.31.4")],
    targets: [
        .target(
            name: "Demucs",
            dependencies: [.product(name: "MLX", package: "mlx-swift"), .product(name: "MLXNN", package: "mlx-swift")],
            exclude: ["LICENSE", "LEEME.md"]),
        .executableTarget(name: "pista-separador", dependencies: ["Demucs", .product(name: "MLX", package: "mlx-swift")]),
    ],
)

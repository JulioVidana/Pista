// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Pista",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PistaCore", swiftSettings: [.enableUpcomingFeature("BareSlashRegexLiterals")]),
        .executableTarget(name: "Pista", dependencies: ["PistaCore"]),
        .testTarget(name: "PistaCoreTests", dependencies: ["PistaCore"]),
    ]
)

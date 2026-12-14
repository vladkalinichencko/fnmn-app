// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "REEDDesignSystem",
    platforms: [.iOS(.v27), .macOS(.v26)],
    products: [
        .library(
            name: "REEDDesignSystem",
            targets: ["REEDDesignSystem"]
        ),
    ],
    targets: [
        .target(name: "REEDDesignSystem"),
        .testTarget(
            name: "REEDDesignSystemTests",
            dependencies: ["REEDDesignSystem"],
            exclude: ["Snapshots"]
        ),
    ]
)

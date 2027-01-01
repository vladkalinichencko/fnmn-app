// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "REEDServer",
    platforms: [.macOS(.v26)],
    products: [
        .library(
            name: "REEDServerCore",
            targets: ["REEDServerCore"]
        ),
        .executable(
            name: "REEDServer",
            targets: ["REEDServer"]
        ),
    ],
    dependencies: [
        .package(name: "REEDCore", path: "../.."),
        .package(name: "REEDDesignSystem", path: "../../Packages/REEDDesignSystem"),
    ],
    targets: [
        .target(
            name: "REEDServerCore",
            dependencies: [
                .product(name: "CorePrimitives", package: "REEDCore"),
                .product(name: "REEDCore", package: "REEDCore"),
            ]
        ),
        .executableTarget(
            name: "REEDServer",
            dependencies: [
                "REEDServerCore",
                .product(name: "REEDDesignSystem", package: "REEDDesignSystem"),
            ]
        ),
        .testTarget(
            name: "REEDServerTests",
            dependencies: ["REEDServerCore", .product(name: "REEDCore", package: "REEDCore")]
        ),
    ]
)

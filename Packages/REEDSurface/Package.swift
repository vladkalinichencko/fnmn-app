// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "REEDSurface",
    platforms: [.iOS(.v27), .macOS(.v26)],
    products: [
        .library(
            name: "CardSurface",
            targets: ["CardSurface"]
        ),
        .library(
            name: "PlateViewer",
            targets: ["PlateViewer"]
        ),
    ],
    dependencies: [
        .package(name: "REEDCore", path: "../.."),
        .package(name: "REEDDesignSystem", path: "../REEDDesignSystem"),
    ],
    targets: [
        .target(
            name: "CardSurface",
            dependencies: [
                .product(name: "CorePrimitives", package: "REEDCore"),
                .product(name: "SearchEngine", package: "REEDCore"),
                .product(name: "REEDDesignSystem", package: "REEDDesignSystem"),
            ]
        ),
        .target(
            name: "PlateViewer",
            dependencies: [
                .product(name: "REEDDesignSystem", package: "REEDDesignSystem"),
            ]
        ),
        .testTarget(
            name: "REEDSurfaceTests",
            dependencies: [
                "CardSurface",
                "PlateViewer",
            ]
        ),
    ]
)

// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "REEDCore",
    platforms: [.iOS(.v27), .macOS(.v15)],
    products: [
        .library(name: "CorePrimitives", targets: ["CorePrimitives"]),
        .library(name: "REEDCore", targets: ["REEDCore"]),
    ],
    targets: [
        .target(name: "CorePrimitives"),
        .target(
            name: "REEDCore",
            dependencies: ["CorePrimitives"]
        ),
        .testTarget(
            name: "CorePrimitivesTests",
            dependencies: ["CorePrimitives"]
        ),
        .testTarget(
            name: "REEDCoreTests",
            dependencies: ["REEDCore", "CorePrimitives"],
            resources: [.copy("Fixtures")]
        ),
    ]
)

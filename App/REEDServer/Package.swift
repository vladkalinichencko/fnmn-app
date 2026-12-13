// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "REEDServer",
    platforms: [.macOS(.v15)],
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
    ],
    targets: [
        .target(
            name: "REEDServerCore",
            dependencies: [.product(name: "REEDCore", package: "REEDCore")]
        ),
        .executableTarget(
            name: "REEDServer",
            dependencies: ["REEDServerCore"]
        ),
        .testTarget(
            name: "REEDServerTests",
            dependencies: ["REEDServerCore", .product(name: "REEDCore", package: "REEDCore")]
        ),
    ]
)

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
    targets: [
        .target(
            name: "REEDServerCore"
        ),
        .executableTarget(
            name: "REEDServer",
            dependencies: ["REEDServerCore"]
        ),
        .testTarget(
            name: "REEDServerTests",
            dependencies: ["REEDServerCore"]
        ),
    ]
)

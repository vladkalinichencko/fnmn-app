// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "REEDCore",
    platforms: [.iOS(.v27), .macOS(.v15)],
    products: [
        .library(name: "CorePrimitives", targets: ["CorePrimitives"]),
        .library(name: "FolderSync", targets: ["FolderSync"]),
        .library(name: "MediaPipeline", targets: ["MediaPipeline"]),
        .library(name: "SearchEngine", targets: ["SearchEngine"]),
        .library(name: "RemoteJobs", targets: ["RemoteJobs"]),
        .library(name: "REEDCore", targets: ["REEDCore"]),
    ],
    targets: [
        .target(name: "CorePrimitives"),
        .target(
            name: "FolderSync",
            dependencies: ["CorePrimitives"]
        ),
        .target(
            name: "MediaPipeline",
            dependencies: ["CorePrimitives"]
        ),
        .target(
            name: "SearchEngine",
            dependencies: ["CorePrimitives"]
        ),
        .target(
            name: "RemoteJobs",
            dependencies: ["CorePrimitives"]
        ),
        .target(
            name: "REEDCore",
            dependencies: ["CorePrimitives", "FolderSync", "MediaPipeline", "SearchEngine", "RemoteJobs"]
        ),
        .testTarget(
            name: "CorePrimitivesTests",
            dependencies: ["CorePrimitives"]
        ),
        .testTarget(
            name: "FolderSyncTests",
            dependencies: ["FolderSync"]
        ),
        .testTarget(
            name: "MediaPipelineTests",
            dependencies: ["MediaPipeline"]
        ),
        .testTarget(
            name: "SearchEngineTests",
            dependencies: ["SearchEngine"]
        ),
        .testTarget(
            name: "RemoteJobsTests",
            dependencies: ["RemoteJobs"]
        ),
        .testTarget(
            name: "REEDCoreTests",
            dependencies: ["REEDCore", "CorePrimitives", "FolderSync", "MediaPipeline", "SearchEngine", "RemoteJobs"],
            resources: [.copy("Fixtures")]
        ),
    ]
)

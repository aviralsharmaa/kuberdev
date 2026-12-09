// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Cluster",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "Cluster", targets: ["Cluster"]),
    ],
    targets: [
        .executableTarget(
            name: "Cluster",
            path: "Sources/Cluster"
        ),
    ]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Argo",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Argo", targets: ["ArgoApp"]),
    ],
    targets: [
        .target(name: "ArgoCore"),
        .executableTarget(name: "ArgoApp", dependencies: ["ArgoCore"]),
    ]
)

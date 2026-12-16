// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Argo",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ArgoCore", targets: ["ArgoCore"]),
        .executable(name: "argo-probe", targets: ["argo-probe"]),
    ],
    targets: [
        .target(name: "ArgoCore"),
        .executableTarget(name: "argo-probe", dependencies: ["ArgoCore"]),
        .testTarget(
            name: "ArgoCoreTests",
            dependencies: ["ArgoCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)

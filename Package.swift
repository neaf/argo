// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Argo",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ArgoCore", targets: ["ArgoCore"]),
        .executable(name: "argo-probe", targets: ["argo-probe"]),
        .executable(name: "Argo", targets: ["ArgoApp"]),
    ],
    targets: [
        // Debug builds keep the login in a file (see LoginStorage); release builds get it only from
        // `scripts/bundle.sh` without `--shared`.
        .target(name: "ArgoCore", swiftSettings: [.define("ARGO_DEV_LOGIN_FILE", .when(configuration: .debug))]),
        .executableTarget(name: "argo-probe", dependencies: ["ArgoCore"]),
        .executableTarget(name: "ArgoApp", dependencies: ["ArgoCore"]),
        .testTarget(
            name: "ArgoCoreTests",
            dependencies: ["ArgoCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)

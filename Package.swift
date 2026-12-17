// swift-tools-version: 6.0
import PackageDescription

// The one login storage switch (docs/Keychain and code signing.md "Choosing the storage at build
// time"): `ARGO_LOGIN_STORAGE=file` or `keychain`, set by `scripts/bundle.sh`. Unset, debug builds
// keep the login in a file and release builds in the keychain.
let loginFile: [SwiftSetting] = switch Context.environment["ARGO_LOGIN_STORAGE"] {
case "file": [.define("ARGO_DEV_LOGIN_FILE")]
case "keychain": []
case nil: [.define("ARGO_DEV_LOGIN_FILE", .when(configuration: .debug))]
case let other?: fatalError("ARGO_LOGIN_STORAGE must be file or keychain, not \(other)")
}

let package = Package(
    name: "Argo",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ArgoCore", targets: ["ArgoCore"]),
        .executable(name: "argo-probe", targets: ["argo-probe"]),
        .executable(name: "Argo", targets: ["ArgoApp"]),
    ],
    targets: [
        .target(name: "ArgoCore", swiftSettings: loginFile),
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

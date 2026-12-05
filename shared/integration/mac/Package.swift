// swift-tools-version: 6.0
import PackageDescription

// The Mac side of the cross-product integration run (shared/integration/run.sh): a small
// command-line adapter over the public API of LifeboatCore and LifeboatHostKit. It holds no
// product logic of its own.
let package = Package(
    name: "LifeboatIntegrationMac",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../../../apple/Packages/LifeboatCore"),
        .package(path: "../../../apple/Packages/BrowserDrivers"),
    ],
    targets: [
        .executableTarget(
            name: "LifeboatIntegrationMac",
            dependencies: [
                .product(name: "LifeboatCore", package: "LifeboatCore"),
                .product(name: "BrowserDriverKit", package: "BrowserDrivers"),
            ]
        ),
        .executableTarget(
            name: "lifeboat-host",
            dependencies: [.product(name: "LifeboatHostKit", package: "LifeboatCore")]
        ),
    ]
)

// swift-tools-version: 6.0
import PackageDescription

// Sidebar, command bar, setup and settings views, plus the AppKit panels that host them.
// Views hold no logic: everything goes through LifeboatCore's facade.
let package = Package(
    name: "LifeboatUI",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LifeboatUI", targets: ["LifeboatUI"]),
    ],
    dependencies: [
        .package(path: "../LifeboatCore"),
        .package(path: "../BrowserDrivers"),
    ],
    targets: [
        .target(
            name: "LifeboatUI",
            dependencies: [
                .product(name: "LifeboatCore", package: "LifeboatCore"),
                .product(name: "BrowserDriverKit", package: "BrowserDrivers"),
                .product(name: "BrowserDrivers", package: "BrowserDrivers"),
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "LifeboatUITests", dependencies: ["LifeboatUI"]),
    ]
)

// swift-tools-version: 6.0
import PackageDescription

// The design system, the sidebar, the command bar, the archive view, the AppKit panels that host
// them, the app shell (menus, hot keys, links, composition root), demo mode and the snapshot
// harness. Views hold no logic: everything goes through LifeboatCore's facade.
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
            resources: [.process("Resources")],
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .testTarget(
            name: "LifeboatUITests",
            dependencies: [
                "LifeboatUI",
                .product(name: "LifeboatCore", package: "LifeboatCore"),
                .product(name: "BrowserDriverKit", package: "BrowserDrivers"),
                .product(name: "BrowserDrivers", package: "BrowserDrivers"),
            ]
        ),
    ]
)

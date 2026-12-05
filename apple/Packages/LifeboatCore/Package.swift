// swift-tools-version: 6.0
import PackageDescription

// Model, storage, Arc import, backup, routing, archive, search and the engines that drive browsers
// through BrowserDriverKit. No AppKit and no SwiftUI in this package.
let package = Package(
    name: "LifeboatCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LifeboatCore", targets: ["LifeboatCore"]),
        // The native-messaging host as a library: a relay between a browser extension and the app.
        // Foundation only, so the host executable stays tiny and starts at once.
        .library(name: "LifeboatHostKit", targets: ["LifeboatHostKit"]),
    ],
    dependencies: [
        .package(path: "../BrowserDrivers"),
    ],
    targets: [
        .target(
            name: "LifeboatCore",
            dependencies: [.product(name: "BrowserDriverKit", package: "BrowserDrivers")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(name: "LifeboatHostKit"),
        .testTarget(
            name: "LifeboatCoreTests",
            dependencies: ["LifeboatCore", .product(name: "BrowserDriverKit", package: "BrowserDrivers")]
        ),
        .testTarget(
            name: "LifeboatHostKitTests",
            dependencies: ["LifeboatHostKit", "LifeboatCore", .product(name: "BrowserDriverKit", package: "BrowserDrivers")]
        ),
    ]
)

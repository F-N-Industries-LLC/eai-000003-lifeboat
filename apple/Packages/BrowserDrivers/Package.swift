// swift-tools-version: 6.0
import PackageDescription

// Two products on purpose.
// BrowserDriverKit is the driver interface and the fake driver. LifeboatCore depends on this alone.
// BrowserDrivers holds the real drivers (Chromium family, Safari), which talk to browsers through Apple Events.
let package = Package(
    name: "BrowserDrivers",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BrowserDriverKit", targets: ["BrowserDriverKit"]),
        .library(name: "BrowserDrivers", targets: ["BrowserDrivers"]),
    ],
    targets: [
        .target(name: "BrowserDriverKit"),
        .target(name: "BrowserDrivers", dependencies: ["BrowserDriverKit"], exclude: ["README.md"]),
        .testTarget(name: "BrowserDriverKitTests", dependencies: ["BrowserDriverKit"]),
        .testTarget(name: "BrowserDriversTests", dependencies: ["BrowserDrivers", "BrowserDriverKit"]),
    ]
)

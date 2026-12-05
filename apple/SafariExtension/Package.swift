// swift-tools-version: 6.0
import PackageDescription

// The Safari web extension's native half as a package, so that its handler can be compiled and
// tested with `swift test` without Xcode, Safari or the app. The app extension target that ships
// (target.yml in this folder, for XcodeGen) compiles the same source file.
let package = Package(
    name: "LifeboatSafariExtension",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LifeboatSafariExtension", targets: ["LifeboatSafariExtension"]),
    ],
    dependencies: [
        .package(path: "../Packages/LifeboatCore"),
    ],
    targets: [
        .target(
            name: "LifeboatSafariExtension",
            dependencies: [.product(name: "LifeboatHostKit", package: "LifeboatCore")]
        ),
        .testTarget(
            name: "LifeboatSafariExtensionTests",
            dependencies: ["LifeboatSafariExtension"]
        ),
    ]
)

// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PlexKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
        .watchOS(.v26),
    ],
    products: [
        .library(name: "PlexKit", targets: ["PlexKit"]),
    ],
    targets: [
        .target(name: "PlexKit"),
        .testTarget(name: "PlexKitTests", dependencies: ["PlexKit"]),
    ]
)

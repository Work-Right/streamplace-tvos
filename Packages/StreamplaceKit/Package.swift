// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StreamplaceKit",
    platforms: [
        .tvOS(.v18),
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "StreamplaceKit", targets: ["StreamplaceKit"]),
    ],
    targets: [
        .target(
            name: "StreamplaceKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "StreamplaceKitTests",
            dependencies: ["StreamplaceKit"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)

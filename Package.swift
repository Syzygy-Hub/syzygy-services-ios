// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SyzygyServices",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "SyzygyServices",
            targets: ["SyzygyServices"]
        ),
        .library(
            name: "SyzygyServicesTesting",
            targets: ["SyzygyServicesTesting"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/Syzygy-Hub/syzygy-foundation-ios", from: "3.5.0")
    ],
    targets: [
        .target(
            name: "SyzygyServices",
            dependencies: [
                .product(name: "SyzygyFoundation", package: "syzygy-foundation-ios")
            ],
            path: "Sources/SyzygyServices"
        ),
        .target(
            name: "SyzygyServicesTesting",
            dependencies: [
                "SyzygyServices",
                .product(name: "SyzygyFoundation", package: "syzygy-foundation-ios")
            ],
            path: "Sources/SyzygyServicesTesting"
        ),
        .testTarget(
            name: "SyzygyServicesTests",
            dependencies: [
                "SyzygyServices",
                "SyzygyServicesTesting"
            ],
            path: "Tests/SyzygyServicesTests"
        )
    ]
)

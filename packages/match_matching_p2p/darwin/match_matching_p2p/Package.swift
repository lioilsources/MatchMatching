// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "match_matching_p2p",
    platforms: [
        .iOS("13.0"),
        .macOS("11.0")
    ],
    products: [
        .library(name: "match-matching-p2p", targets: ["match_matching_p2p"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        .target(
            name: "match_matching_p2p",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework")
            ]
        )
    ]
)

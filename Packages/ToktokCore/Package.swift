// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ToktokCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "ToktokCore", targets: ["ToktokCore"]),
    ],
    targets: [
        .target(
            name: "ToktokCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ToktokCoreTests",
            dependencies: ["ToktokCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)

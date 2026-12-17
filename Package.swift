// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "DeepDive",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "deepdive",
            path: "Sources/DeepDive",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "DeepDiveTests",
            dependencies: ["deepdive"],
            path: "Tests/DeepDiveTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)

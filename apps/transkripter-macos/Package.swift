// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Transkripter",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "1.1.1"),
    ],
    targets: [
        .executableTarget(
            name: "Transkripter",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
            ],
            path: "Sources/Transkripter",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)

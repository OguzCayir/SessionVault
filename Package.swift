// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SessionVault",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "SessionVault", path: "Sources/SessionVault",
                          swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "SessionVaultTests", dependencies: ["SessionVault"],
                    path: "Tests/SessionVaultTests",
                    swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)

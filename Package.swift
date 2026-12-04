// swift-tools-version: 5.9
import PackageDescription

// Test harness for the shared production core; the apps continue using their Xcode targets.
let package = Package(
    name: "MeloXLocalLibrary",
    platforms: [.macOS("15.0"), .iOS(.v17)],
    products: [.library(name: "MeloXLocalLibrary", targets: ["MeloXLocalLibrary"])],
    dependencies: [.package(url: "https://github.com/jeonghi/TagLibSwift.git", revision: "a36e48f43a4cea1fd41baa0c90acdb6f35444800")],
    targets: [
        .target(name: "MeloXLocalLibrary", dependencies: [.product(name: "TagLibSwift", package: "TagLibSwift")],
                path: "MeloXShared/LocalLibrary", swiftSettings: [.interoperabilityMode(.Cxx)]),
        .testTarget(name: "MeloXLocalLibraryTests", dependencies: ["MeloXLocalLibrary"],
                    path: "Tests/LocalLibrary", exclude: ["CoreChecks.swift", "AudioPlaybackFormatChecks.swift", "DesktopProjectionChecks.swift"], swiftSettings: [.interoperabilityMode(.Cxx)])
    ]
)

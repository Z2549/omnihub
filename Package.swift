// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OmniHub",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "OmniHub", targets: ["OmniHub"])
    ],
    targets: [
        .executableTarget(
            name: "OmniHub",
            path: "Sources/OmniHub",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement")
            ]
        )
    ],
    swiftLanguageVersions: [.v5]
)
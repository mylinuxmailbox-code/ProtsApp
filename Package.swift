// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ProtsApp",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "ProtsApp",
            targets: ["ProtsApp"]
        )
    ],
    targets: [
        .executableTarget(
            name: "ProtsApp",
            path: "Sources/ProtsApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("LocalAuthentication"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("MetalPerformanceShaders"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Vision"),
                .linkedFramework("Network"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "ProtsAppTests",
            dependencies: ["ProtsApp"],
            path: "Tests/ProtsAppTests"
        )
    ]
)

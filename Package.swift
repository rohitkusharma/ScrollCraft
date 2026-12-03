// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AutoScroll",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AutoScroll", targets: ["AutoScroll"])
    ],
    targets: [
        .target(
            name: "AutoScrollCore",
            path: "Sources/AutoScrollCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "AutoScroll",
            dependencies: ["AutoScrollCore"],
            path: "Sources/AutoScroll"
        ),
        .testTarget(
            name: "AutoScrollTests",
            dependencies: ["AutoScrollCore"],
            path: "Tests/AutoScrollTests"
        )
    ]
)

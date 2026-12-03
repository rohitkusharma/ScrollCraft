// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ScrollCraft",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ScrollCraft", targets: ["ScrollCraft"])
    ],
    targets: [
        .target(
            name: "ScrollCraftCore",
            path: "Sources/ScrollCraftCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "ScrollCraft",
            dependencies: ["ScrollCraftCore"],
            path: "Sources/ScrollCraft"
        ),
        .testTarget(
            name: "ScrollCraftTests",
            dependencies: ["ScrollCraftCore"],
            path: "Tests/ScrollCraftTests"
        )
    ]
)

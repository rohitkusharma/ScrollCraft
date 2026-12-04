// swift-tools-version: 6.0
// Module: Package manifest defining ScrollCraftCore, the ScrollCraft menu bar executable, and unit tests.
import PackageDescription

let package = Package(
    name: "ScrollCraft",
    // Require macOS 14+ to use modern SwiftUI MenuBarExtra and concurrency APIs cleanly.
    platforms: [
        .macOS(.v14)
    ],
    // Expose the main ScrollCraft app binary as the package product.
    products: [
        .executable(name: "ScrollCraft", targets: ["ScrollCraft"])
    ],
    targets: [
        // Core engine, HID device tracking, math, state machine, persistence, and AppKit overlay module.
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
        // SwiftUI menu bar application UI and coordinator layer depending on ScrollCraftCore.
        .executableTarget(
            name: "ScrollCraft",
            dependencies: ["ScrollCraftCore"],
            path: "Sources/ScrollCraft"
        ),
        // Unit test suite validating ScrollCraftCore logic.
        .testTarget(
            name: "ScrollCraftTests",
            dependencies: ["ScrollCraftCore"],
            path: "Tests/ScrollCraftTests"
        )
    ]
)

// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacWinExplorer",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "ExplorerCore",
            path: "Sources/ExplorerCore"
        ),
        .executableTarget(
            name: "Explorer",
            dependencies: ["ExplorerCore"],
            path: "Sources/Explorer",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("CoreServices"),
            ]
        ),
        .testTarget(
            name: "ExplorerTests",
            dependencies: ["ExplorerCore"],
            path: "Tests/ExplorerTests"
        ),
    ]
)

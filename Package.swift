// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacWinExplorer",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Explorer",
            path: "Sources/Explorer",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("CoreServices"),
            ]
        )
    ]
)

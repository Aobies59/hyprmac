// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "HyprMac",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "HyprMac",
            path: "Sources/HyprMac"
        )
    ]
)

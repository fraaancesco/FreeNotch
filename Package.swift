// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FreeNotch",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "FreeNotch", path: "Sources/FreeNotch")
    ]
)

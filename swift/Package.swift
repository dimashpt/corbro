// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Corbro",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Corbro", path: "Sources/Corbro"),
    ]
)

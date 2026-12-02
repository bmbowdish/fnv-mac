// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FNVInstaller",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "FNVInstaller", path: "Sources/FNVInstaller")
    ]
)

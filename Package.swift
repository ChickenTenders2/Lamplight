// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "Lamplight",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "Lamplight", path: "Sources/Lamplight")]
)

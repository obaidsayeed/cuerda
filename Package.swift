// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Cuerda",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Cuerda", path: "Sources/Cuerda")
    ]
)

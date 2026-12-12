// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SimpleDock",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SimpleDock", targets: ["SimpleDock"])],
    targets: [
        .executableTarget(name: "SimpleDock"),
        .testTarget(
            name: "SimpleDockTests",
            dependencies: ["SimpleDock"],
            path: "tests/SimpleDockTests"
        ),
    ]
)

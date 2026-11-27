// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SayIt",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "SayIt", targets: ["SayIt"])],
    targets: [
        .executableTarget(name: "SayIt"),
        .testTarget(name: "SayItTests", dependencies: ["SayIt"])
    ]
)

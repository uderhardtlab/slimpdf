// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Slim",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "SlimCore", resources: [.copy("Resources")]),
        .executableTarget(name: "slim", dependencies: ["SlimCore"]),
        .executableTarget(name: "SlimApp", dependencies: ["SlimCore"]),
        .testTarget(name: "SlimCoreTests", dependencies: ["SlimCore"]),
        .testTarget(name: "SlimAppTests", dependencies: ["SlimApp", "SlimCore"]),
    ],
    swiftLanguageModes: [.v5]
)

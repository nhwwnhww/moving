// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "RawLab",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "RawLab", targets: ["RawLabApp"])],
    targets: [
        .target(name: "RawCore", path: "Sources/RawCore"),
        .target(name: "EditEngine", dependencies: ["RawCore"], path: "Sources/EditEngine"),
        .target(name: "DevelopPanels", dependencies: ["EditEngine", "RawCore"], path: "Sources/DevelopPanels"),
        .executableTarget(name: "RawLabApp", dependencies: ["RawCore", "EditEngine", "DevelopPanels"], path: "Sources/RawLabApp"),
        .testTarget(name: "RawCoreTests", dependencies: ["RawCore"], path: "Tests/RawCoreTests"),
        .testTarget(name: "EditEngineTests", dependencies: ["EditEngine"], path: "Tests/EditEngineTests"),
        .testTarget(name: "IntegrationTests", dependencies: ["RawCore", "EditEngine"], path: "Tests/IntegrationTests"),
    ],
    swiftLanguageModes: [.v5]
)

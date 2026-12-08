// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "RawLab",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "RawLab", targets: ["RawLabApp"])],
    targets: [
        .systemLibrary(name: "CLibRaw", path: "Sources/CLibRaw"),
        .target(
            name: "RawCore",
            dependencies: ["CLibRaw"],
            path: "Sources/RawCore",
            cSettings: [.unsafeFlags(["-I/opt/homebrew/opt/libraw/include"])],
            linkerSettings: [.unsafeFlags(["-L/opt/homebrew/opt/libraw/lib", "-lraw_r", "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/opt/libraw/lib"])]
        ),
        .target(name: "EditEngine", dependencies: ["RawCore"], path: "Sources/EditEngine"),
        .target(name: "VideoEngine", dependencies: ["EditEngine"], path: "Sources/VideoEngine"),
        .target(name: "DevelopPanels", dependencies: ["EditEngine", "RawCore"], path: "Sources/DevelopPanels"),
        .executableTarget(name: "RawLabApp", dependencies: ["RawCore", "EditEngine", "VideoEngine", "DevelopPanels"], path: "Sources/RawLabApp"),
        .testTarget(name: "RawCoreTests", dependencies: ["RawCore"], path: "Tests/RawCoreTests"),
        .testTarget(name: "EditEngineTests", dependencies: ["EditEngine"], path: "Tests/EditEngineTests"),
        .testTarget(name: "VideoEngineTests", dependencies: ["VideoEngine", "EditEngine"], path: "Tests/VideoEngineTests"),
        .testTarget(name: "IntegrationTests", dependencies: ["RawCore", "EditEngine"], path: "Tests/IntegrationTests"),
    ],
    swiftLanguageModes: [.v5]
)

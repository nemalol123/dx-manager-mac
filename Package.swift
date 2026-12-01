// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DXManager",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "DXManager", targets: ["DXManager"]),
        .executable(name: "dxbench", targets: ["dxbench"]),
    ],
    targets: [
        .target(name: "DXCore"),
        .target(name: "DXEngine", dependencies: ["DXCore"]),
        .executableTarget(name: "DXManager", dependencies: ["DXCore", "DXEngine"]),
        .executableTarget(name: "dxbench", dependencies: ["DXCore", "DXEngine"]),
        .testTarget(name: "DXCoreTests", dependencies: ["DXCore", "DXEngine"]),
    ]
)

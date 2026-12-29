// swift-tools-version:6.2
import PackageDescription

let wire: Target.Dependency = .product(name: "ViyProtocol", package: "Shared")

let package = Package(
    name: "Host",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(path: "../Shared"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
    ],
    targets: [
        .target(name: "ViyCore", dependencies: [wire]),
        .target(name: "ViyNetwork", dependencies: [wire]),
        .target(name: "ViyRunner", dependencies: ["ViyCore", "ViyNetwork", wire]),
        .target(name: "ViyImageBuilder", dependencies: ["ViyCore", "ViyRunner", wire], resources: [.embedInCode("Resources/setup-13.json"), .embedInCode("Resources/setup-14.json"), .embedInCode("Resources/setup-15.json"), .embedInCode("Resources/setup-26.json"), .embedInCode("Resources/catalog.json")]),
        .target(name: "ViyTest", dependencies: ["ViyCore", wire]),
        .target(name: "ViyMCP", dependencies: ["ViyCore", wire, .product(name: "MCP", package: "swift-sdk")]),
        .executableTarget(
            name: "viy",
            dependencies: ["ViyCore", "ViyRunner", "ViyImageBuilder", "ViyMCP", wire, .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .executableTarget(name: "viy-ocr"),
        // Its program is `ViyVM.app/Contents/MacOS/ViyVM`.
        .executableTarget(name: "ViyVMApp", dependencies: ["ViyCore", "ViyImageBuilder", "ViyNetwork", wire]),
        .executableTarget(name: "viy-e2e", dependencies: ["ViyCore", "ViyImageBuilder", wire]),
        .testTarget(name: "ViyCoreTests", dependencies: ["ViyCore", "viy-ocr", wire]),
        .testTarget(name: "ViyTestTests", dependencies: ["ViyTest", "ViyCore", wire]),
        // Tests that ViyVM has written. They are only compiled: no test program has them in it, so they never start a VM.
        .target(name: "MadeSamples", dependencies: ["ViyTest"], path: "Tests/MadeSamples"),
        .testTarget(name: "ViyNetworkTests", dependencies: ["ViyNetwork", wire]),
        .testTarget(name: "ViyImageBuilderTests", dependencies: ["ViyImageBuilder", "ViyCore", wire]),
        .testTarget(name: "ViyVMAppTests", dependencies: ["ViyVMApp", "ViyCore", "ViyImageBuilder", "ViyNetwork", wire]),
        .testTarget(name: "ViyCLITests", dependencies: ["viy", wire]),
        .testTarget(name: "ViyMCPTests", dependencies: ["ViyMCP", "ViyCore", wire, .product(name: "MCP", package: "swift-sdk")]),
        .testTarget(name: "ViyRunnerTests", dependencies: ["ViyRunner", "ViyCore", wire]),
    ]
)

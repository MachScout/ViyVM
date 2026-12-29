// swift-tools-version:6.2
import PackageDescription

// In a project of its own: .package(url: "https://github.com/MachScout/ViyVM.git", from: "0.1.0")
let package = Package(
    name: "Examples",
    platforms: [.macOS("15.0")],
    dependencies: [.package(name: "ViyVM", path: "..")],
    targets: [.testTarget(name: "Examples", dependencies: [.product(name: "ViyTest", package: "ViyVM")])]
)

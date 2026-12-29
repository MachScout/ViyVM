// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "LuLuTests",
    platforms: [.macOS("15.0")],
    dependencies: [.package(name: "ViyVM", path: "../..")],
    targets: [.testTarget(name: "LuLu", dependencies: [.product(name: "ViyTest", package: "ViyVM")])]
)

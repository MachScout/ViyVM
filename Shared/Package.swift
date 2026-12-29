// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Shared",
    platforms: [.macOS("13.0")],
    products: [.library(name: "ViyProtocol", targets: ["ViyProtocol"])],
    targets: [
        .target(name: "ViyProtocol"),
        .testTarget(name: "ViyProtocolTests", dependencies: ["ViyProtocol"]),
    ]
)

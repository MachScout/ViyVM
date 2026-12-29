// swift-tools-version:6.2
import PackageDescription

// Guests run macOS 13 and later, so this package keeps its own deployment target.
let package = Package(
    name: "Guest",
    platforms: [.macOS("13.0")],
    dependencies: [.package(path: "../Shared")],
    targets: [
        .target(name: "ViyGuestCore", dependencies: [.product(name: "ViyProtocol", package: "Shared")]),
        .executableTarget(name: "ViyGuestTools", dependencies: ["ViyGuestCore"]),
        .executableTarget(name: "viy-guest-daemon", dependencies: ["ViyGuestCore"]),
        .testTarget(name: "ViyGuestCoreTests", dependencies: ["ViyGuestCore", .product(name: "ViyProtocol", package: "Shared")]),
    ]
)

// swift-tools-version:6.2
import PackageDescription

// Only the library for tests, so that other projects can take it by a tag of this repository without the rest.
// ViyVM itself is built from the packages in Shared, Guest and Host: scripts/build.sh.
let package = Package(
    name: "ViyVM",
    platforms: [.macOS("15.0")],
    products: [.library(name: "ViyTest", targets: ["ViyTest"])],
    targets: [
        .target(name: "ViyProtocol", path: "Shared/Sources/ViyProtocol"),
        .target(name: "ViyCore", dependencies: ["ViyProtocol"], path: "Host/Sources/ViyCore"),
        .target(name: "ViyTest", dependencies: ["ViyCore", "ViyProtocol"], path: "Host/Sources/ViyTest"),
    ]
)

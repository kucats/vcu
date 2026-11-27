// swift-tools-version: 6.0
import PackageDescription

let package = Package(name: "vcu", platforms: [.macOS(.v15)], products: [
    .executable(name: "vcu-probe", targets: ["vcu-probe"]),
    .executable(name: "vcu-dark", targets: ["vcu-dark"]),
    .executable(name: "vcud", targets: ["vcud"]),
    .executable(name: "vcu-mcp", targets: ["vcu-mcp"]),
    .library(name: "VCUCore", targets: ["VCUCore"]),
], targets: [
    .executableTarget(name: "vcu-probe"),
    .executableTarget(name: "vcu-dark"),
    .target(name: "VDisplay", path: "Sources/VDisplay", publicHeadersPath: "include", cSettings: [.unsafeFlags(["-fobjc-arc"])], linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("CoreGraphics")]),
    .target(name: "VCUCore"),
    .executableTarget(name: "vcud", dependencies: ["VDisplay", "VCUCore"]),
    .executableTarget(name: "vcu-mcp", dependencies: ["VCUCore"]),
    .testTarget(name: "vcuTests", dependencies: ["VCUCore"]),
])

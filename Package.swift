// swift-tools-version: 6.0
import PackageDescription

let package = Package(name: "vcu-probe", platforms: [.macOS(.v15)],
                      targets: [.executableTarget(name: "vcu-probe")])

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "PlugBar",
  platforms: [.macOS(.v14)],
  targets: [
    .executableTarget(name: "PlugBar", path: "Sources/PlugBar")
  ]
)

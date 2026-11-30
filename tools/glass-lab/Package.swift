// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "GlassLab",
  platforms: [.macOS(.v27)],
  targets: [
    .executableTarget(name: "GlassLab"),
  ]
)

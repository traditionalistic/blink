// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Blink",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "Blink", targets: ["Blink"])],
  targets: [
    .target(name: "Blink", resources: [.process("Render/Shaders.metal")]),
    .testTarget(name: "BlinkTests", dependencies: ["Blink"]),
    .testTarget(name: "BlinkBenchmarks", dependencies: ["Blink"]),
  ],
  swiftLanguageModes: [.v6]
)

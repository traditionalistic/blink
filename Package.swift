// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Blink",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "Blink", targets: ["Blink"])],
  targets: [
    // Release specialization is needed for views defined in the consuming module.
    // SwiftPM accepts this flag for local and revision-pinned dependencies. See docs/using-blink.md.
    .target(name: "Blink", resources: [.process("Render/Shaders.metal")],
            swiftSettings: [.unsafeFlags(["-cross-module-optimization"], .when(configuration: .release))]),
    // Resources — asset catalog для `Image(_:bundle:)` (Task 3 плана 21) и TestEffects.metal: SwiftPM собирает его в
    // default.metallib бандла ресурсов тестов — функция для `LayerEffect(function:bundle: .module)` (Task 10 плана 21).
    .testTarget(name: "BlinkTests", dependencies: ["Blink"], resources: [.process("Resources")]),
    .testTarget(name: "BlinkBenchmarks", dependencies: ["Blink"]),
  ],
  swiftLanguageModes: [.v6]
)

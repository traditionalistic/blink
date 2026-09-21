// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Blink",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "Blink", targets: ["Blink"])],
  targets: [
    // -cross-module-optimization: view объявляются в другом модуле (тесты, демо), и без него дженерики
    // Reconciler/View не специализируются через границу модуля.
    .target(name: "Blink", resources: [.process("Render/Shaders.metal")],
            swiftSettings: [.unsafeFlags(["-cross-module-optimization"], .when(configuration: .release))]),
    .testTarget(name: "BlinkTests", dependencies: ["Blink"]),
    .testTarget(name: "BlinkBenchmarks", dependencies: ["Blink"]),
  ],
  swiftLanguageModes: [.v6]
)

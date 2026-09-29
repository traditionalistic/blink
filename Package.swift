// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Blink",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "Blink", targets: ["Blink"])],
  targets: [
    // -cross-module-optimization: view объявляются в другом модуле (тесты, демо), и без него дженерики
    // Reconciler/View не специализируются через границу модуля.
    // Плата: unsafeFlags запрещены SwiftPM в зависимостях по версии, то есть пакет нельзя подключить как
    // версионную удалённую зависимость. Blink подключается по пути (демо); бинарная поставка или @inlinable
    // на горячих дженериках — решение отдельным подпроектом, когда появится внешний потребитель.
    .target(name: "Blink", resources: [.process("Render/Shaders.metal")],
            swiftSettings: [.unsafeFlags(["-cross-module-optimization"], .when(configuration: .release))]),
    // Resources — asset catalog для `Image(_:bundle:)` (Task 3 плана 21) и TestEffects.metal: SwiftPM собирает его в
    // default.metallib бандла ресурсов тестов — функция для `LayerEffect(function:bundle: .module)` (Task 10 плана 21).
    .testTarget(name: "BlinkTests", dependencies: ["Blink"], resources: [.process("Resources")]),
    .testTarget(name: "BlinkBenchmarks", dependencies: ["Blink"]),
  ],
  swiftLanguageModes: [.v6]
)

#if canImport(UIKit)
import QuartzCore
import UIKit
import XCTest
@testable import Blink

/// Счётчик сборок содержимого `TimelineView` (класс, не `@State`: собственная запись в него не должна будить дерево).
@UIActor private final class BuildCounter { var count = 0 }

/// План 22, решение 5: настоящий `BlinkHostView` на весь экран в окне, одна `TimelineView(.animation)` с кружком по
/// времени кадра; за 1 с считаем сборки содержимого. Печать одна и та же на симуляторе и устройстве; assert — только
/// на устройстве вне Low Power Mode (там частота дисплея урезана до 30 Гц).
final class TimelineCadenceBenchmark: XCTestCase {
  @MainActor func testTimelineCadence() async throws {
    let size = UIScreen.main.bounds.size
    let window = UIWindow(frame: CGRect(origin: .zero, size: size))
    let view = BlinkHostView(frame: window.bounds)
    window.addSubview(view)
    window.makeKeyAndVisible()
    let counter = BuildCounter()
    let scene = Scene(viewport: SIMD2(Float(size.width), Float(size.height)))
    await Task { @UIActor in
      scene.setContent(TimelineView(.animation) { context in
        counter.count += 1
        return Circle().trim(from: 0, to: Float(context.time.truncatingRemainder(dividingBy: 1)))
          .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
          .frame(width: 40, height: 40)
      })
      scene.commit()
    }.value
    let loop = try view.attach(scene: scene)
    defer { loop.stop(); window.isHidden = true }

    try await Task.sleep(for: .milliseconds(300))   // разогрев: пайплайны, первые drawable
    let (c0, t0) = (await Task { @UIActor in counter.count }.value, CACurrentMediaTime())
    try await Task.sleep(for: .seconds(1))
    let (c1, t1) = (await Task { @UIActor in counter.count }.value, CACurrentMediaTime())
    let presented = loop.stats.fps   // темп по последним 120 показанным кадрам
    let builds = Double(c1 - c0) / (t1 - t0)
    let maxHz = UIScreen.main.maximumFramesPerSecond
    print("timeline cadence \(Int(builds.rounded())) Hz, presented \(Int(presented.rounded())) Hz (display max \(maxHz))")

    #if !targetEnvironment(simulator)
    if ProcessInfo.processInfo.isLowPowerModeEnabled {
      print("skipped assert: Low Power Mode")
    } else {
      XCTAssertGreaterThanOrEqual(builds, 0.9 * Double(maxHz))
    }
    #else
    print("skipped assert: simulator")
    #endif
  }
}
#endif

#if canImport(UIKit)
import QuartzCore
import UIKit
import XCTest
@testable import Blink

/// Счётчик сборок содержимого `TimelineView` (класс, не `@State`: собственная запись в него не должна будить дерево).
@UIActor private final class BuildCounter { var count = 0 }

/// Эталон: обычный `CADisplayLink` на main run loop с тем же диапазоном частот, что у `FrameLoop`; считает свои тики.
@MainActor private final class LinkCounter: NSObject {
  var ticks = 0
  @objc func tick() { ticks += 1 }
}

private extension ProcessInfo.ThermalState {
  /// Имя для печати: у импортированного NS_ENUM интерполяция даёт rawValue, а не имя случая.
  var name: String {
    switch self {
    case .nominal: "nominal"
    case .fair: "fair"
    case .serious: "serious"
    case .critical: "critical"
    @unknown default: "unknown"
    }
  }
}

/// План 22, решение 5: настоящий `BlinkHostView` на весь экран в окне, одна `TimelineView(.animation)` с кружком по
/// времени кадра; за 1 с считаем сборки содержимого. Печать одна и та же на симуляторе и устройстве; assert — только
/// на устройстве: сборки были всегда, частота — вне Low Power Mode (там ProMotion-iPhone держит 60 Гц, а
/// `maximumFramesPerSecond` остаётся 120) и вне thermal serious/critical (система режет частоту кадров).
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
    let links = LinkCounter()
    let link = CADisplayLink(target: links, selector: #selector(LinkCounter.tick))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)   // как у FrameLoop
    link.add(to: .main, forMode: .common)
    defer { link.invalidate(); loop.stop(); window.isHidden = true }

    try await Task.sleep(for: .milliseconds(300))   // разогрев: пайплайны, первые drawable
    let (c0, l0, s0, t0) = (await Task { @UIActor in counter.count }.value, links.ticks, loop.stats, CACurrentMediaTime())
    try await Task.sleep(for: .seconds(1))
    let (c1, l1, t1) = (await Task { @UIActor in counter.count }.value, links.ticks, CACurrentMediaTime())
    // presented — `stats.fps`: скользящая частота по последним 120 показанным кадрам; колбэки и пропуски — разность
    // монотонных счётчиков за секунду замера (решение 1 плана 23).
    let stats = loop.stats
    let presented = stats.fps
    // Пропуск — только когда не тикал и эталон: хоста на экране нет. Эталон тикал, а сборок нет — это и есть регресс
    // (assert ниже). После guard linkHz > 0 — деление в печати безопасно.
    guard l1 > l0 else {
      print("skipped: no on-screen host (display link not delivering)")
      throw XCTSkip("no on-screen host (display link not delivering)")
    }
    let builds = Double(c1 - c0) / (t1 - t0)
    let linkHz = Double(l1 - l0) / (t1 - t0)
    let maxHz = UIScreen.main.maximumFramesPerSecond
    let thermal = ProcessInfo.processInfo.thermalState
    print("timeline cadence \(Int(builds.rounded())) Hz, presented \(Int(presented.rounded())) Hz (display max \(maxHz))")
    // Хоп — по окну последних 120 vsync-commit'ов сцены: на 120 Гц это секунда замера, реже — захватывает разогрев.
    let hop = scene.stats
    print(String(format: "link callbacks %.0f Hz, missed %ld, hop avg %.0f µs max %.0f µs",
                 Double(stats.callbackCount - s0.callbackCount) / (t1 - t0), stats.missedCount - s0.missedCount,
                 hop.average(.hop) * 1e6, hop.maximum(.hop) * 1e6))
    let ratio = String(format: "%.2f", builds / linkHz)
    print("display link \(Int(linkHz.rounded())) Hz, builds/link \(ratio), thermal \(thermal.name)")
    print(String(format: "gpu avg %.2f ms, load %.0f%%", stats.average(.gpu) * 1000, stats.gpuLoad * 100))

    #if !targetEnvironment(simulator)
    XCTAssertGreaterThan(stats.average(.gpu), 0, "completion-обработчик не пишет время GPU")
    XCTAssertGreaterThan(c1, c0, "эталонный display link тикал, а содержимое TimelineView не собиралось")
    if ProcessInfo.processInfo.isLowPowerModeEnabled {
      print("skipped assert: Low Power Mode")
    } else if thermal == .serious || thermal == .critical {
      print("skipped assert: thermal \(thermal.name)")
    } else {
      XCTAssertGreaterThanOrEqual(builds, 0.9 * Double(maxHz))
    }
    #else
    print("skipped assert: simulator")
    #endif
  }
}
#endif

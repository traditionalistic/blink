#if canImport(UIKit)
import QuartzCore
import UIKit
import ImageIO
import XCTest
@testable import Blink

/// Счётчик сборок содержимого `TimelineView` (класс, не `@State`: собственная запись в него не должна будить дерево).
@UIActor private final class BuildCounter { var count = 0 }

/// Решения 4–5 плана 23: Binding'и `@State` сцены сна — тест меняет состояние, как касание.
@UIActor private final class Switches {
  var on: Binding<Bool>?
  var image: Binding<Bool>?
  nonisolated init() {}
}

/// Переключатель (цвет и ширина), картинка по флагу и скролл — под запись смещения с main.
private struct Sleeper: View {
  let switches: Switches
  let png: Data
  @State private var on = false
  @State private var image = false
  var body: some View {
    switches.on = $on
    switches.image = $image
    return VStack {
      Rectangle(fill: on ? .white : RGBA(r: 0.3, g: 0.3, b: 0.3)).frame(width: on ? 120 : 40, height: 40)
      if image { Image(data: png).frame(width: 100, height: 100) }
      ScrollView { Rectangle(fill: .white).frame(height: 4000) }.frame(height: 200)
    }
  }
}

/// PNG side×side: декод (полный inflate) идёт дольше 4 пустых колбэков, после которых цикл засыпает.
private func bigPNG(side: Int = 4096) -> Data {
  let space = CGColorSpaceCreateDeviceRGB()
  let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
  let colors = [CGColor(colorSpace: space, components: [1, 0, 0, 1])!, CGColor(colorSpace: space, components: [0, 0.3, 1, 1])!]
  ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1])!,
                         start: .zero, end: CGPoint(x: side, y: side), options: [])
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
  CGImageDestinationFinalize(dest)
  return data as Data
}

/// Хост на весь экран в окне; сцену держит кортеж.
@MainActor private func onScreen(_ content: @escaping @UIActor @Sendable (Scene) -> Void) async throws
  -> (UIWindow, Scene, FrameLoop) {
  let size = UIScreen.main.bounds.size
  let window = UIWindow(frame: CGRect(origin: .zero, size: size))
  let view = BlinkHostView(frame: window.bounds)
  window.addSubview(view)
  window.makeKeyAndVisible()
  let scene = Scene(viewport: SIMD2(Float(size.width), Float(size.height)))
  await Task { @UIActor in content(scene); scene.commit() }.value
  let loop = try view.attach(scene: scene)
  #if !targetEnvironment(simulator)
  loop.measuresPresentation = true
  #endif
  return (window, scene, loop)
}

/// Колбэки display link'а идут вообще: в SwiftPM-процессе тестов без хоста drawable не возвращаются, и цикл встаёт
/// после первых кадров — замерять сон там нечего. Проверка одна на процесс: 0.3 с `TimelineView(.animation)`.
@MainActor private var linkDelivers: Bool?

@MainActor private func requireLiveLink() async throws {
  if linkDelivers == nil {
    let (window, scene, loop) = try await onScreen {
      $0.setContent(TimelineView(.animation) { c in
        Rectangle(fill: .white).frame(width: Float(c.time.truncatingRemainder(dividingBy: 1)) * 100, height: 10)
      })
    }
    try await Task.sleep(for: .milliseconds(300))
    linkDelivers = loop.stats.presentedCount >= 10   // хост отдаёт drawable; preflight отдачи, не видимости
    withExtendedLifetime(scene) { loop.stop() }
    window.isHidden = true
  }
  if linkDelivers != true {
    print("skipped: no on-screen host (display link not delivering)")
    throw XCTSkip("no on-screen host (display link not delivering)")
  }
}

/// Колбэков за `ms` миллисекунд.
@MainActor private func callbacks(_ loop: FrameLoop, over ms: Int) async throws -> Int {
  let c0 = loop.stats.callbackCount
  try await Task.sleep(for: .milliseconds(ms))
  return loop.stats.callbackCount - c0
}

/// Ждёт (≤ `limit` с) отдачу кадра сверх `count`; не проверяет видимость его пикселей.
/// Нативная задержка видимости sparse-кадров не проверена: timestamp может отсутствовать у видимого кадра.
@MainActor private func submission(after count: Int, _ loop: FrameLoop, limit: Double = 0.5) async -> Bool {
  let deadline = CACurrentMediaTime() + limit
  while CACurrentMediaTime() < deadline {
    if loop.stats.presentedCount > count { return true }
    try? await Task.sleep(for: .milliseconds(1))
  }
  return false
}

/// Решение 4 плана 23: сон цикла в покое и пробуждения — на настоящем хосте на экране. Спит: колбэков нет 100 мс.
@MainActor private func assertAsleep(_ loop: FrameLoop, _ what: String, line: UInt = #line) async throws {
  let n = try await callbacks(loop, over: 100)
  XCTAssertEqual(n, 0, "цикл не спит: \(what)", line: line)
}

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
/// времени кадра — появляется после сна цикла на статичном экране (решение 5 плана 23); за 1 с считаем сборки содержимого. Печать одна и та же на симуляторе и устройстве; assert — только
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
    await Task { @UIActor in scene.setContent(Rectangle(fill: .black)); scene.commit() }.value
    let loop = try view.attach(scene: scene)
    #if !targetEnvironment(simulator)
    loop.measuresPresentation = true   // нативные подтверждения показа — только в SDK устройства
    #endif
    let links = LinkCounter()
    let link = CADisplayLink(target: links, selector: #selector(LinkCounter.tick))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)   // как у FrameLoop
    link.add(to: .main, forMode: .common)
    defer { link.invalidate(); loop.stop(); window.isHidden = true }

    // Решение 5 плана 23: каденс — после сна цикла. Статичный экран 0.3 с (цикл засыпает), затем TimelineView.
    try await Task.sleep(for: .milliseconds(300))
    await Task { @UIActor in
      scene.setContent(TimelineView(.animation) { context in
        counter.count += 1
        return Circle().trim(from: 0, to: Float(context.time.truncatingRemainder(dividingBy: 1)))
          .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
          .frame(width: 40, height: 40)
      })
      scene.commit()
    }.value
    try await Task.sleep(for: .milliseconds(300))   // разогрев: пайплайны, первые drawable
    let (c0, l0, s0, t0) = (await Task { @UIActor in counter.count }.value, links.ticks, loop.stats, CACurrentMediaTime())
    try await Task.sleep(for: .seconds(1))
    let (c1, l1, stats, t1) = (await Task { @UIActor in counter.count }.value, links.ticks, loop.stats, CACurrentMediaTime())
    // Сборки, отдача, нативные подтверждения показа, колбэки и пропуски — в одном окне s0…stats / t0…t1.
    let submitted = Double(stats.presentedCount - s0.presentedCount) / (t1 - t0)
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
    #if targetEnvironment(simulator)
    let display = "native-confirmed unavailable (simulator)"
    #else
    let displayed = Double(stats.displayedCount - s0.displayedCount) / (t1 - t0)
    let display = "native-confirmed \(Int(displayed.rounded())) Hz (\(stats.displayedCount - s0.displayedCount) frames, incomplete)"
    #endif
    print("timeline cadence \(Int(builds.rounded())) Hz, submitted \(Int(submitted.rounded())) Hz (\(stats.presentedCount - s0.presentedCount) frames), \(display) (display max \(maxHz))")
    // Хоп — по окну последних 120 vsync-commit'ов сцены: на 120 Гц это секунда замера, реже — захватывает разогрев.
    let hop = scene.stats
    #if targetEnvironment(simulator)
    let late = ""   // presented-обработчика в SDK симулятора нет
    #else
    let late = " confirmed-late \(stats.lateCount - s0.lateCount), unconfirmed callbacks \(stats.unconfirmedCount - s0.unconfirmedCount)"
    #endif
    print(String(format: "link callbacks %.0f Hz, missed %ld, hop avg %.0f µs max %.0f µs",
                 Double(stats.callbackCount - s0.callbackCount) / (t1 - t0), stats.missedCount - s0.missedCount,
                 hop.average(.hop) * 1e6, hop.maximum(.hop) * 1e6) + late)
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
      XCTAssertGreaterThanOrEqual(displayed, 0.9 * Double(maxHz), "нативные подтверждения показа реже 90% частоты экрана")
    }
    #else
    print("skipped assert: simulator")
    #endif
  }

  /// Решение 5 плана 23: колбэков за 1 с покоя на экране (`idle wakeups`) — ≤ 4, за первые 0.5 с после 0.2 с покоя — ≤ 2;
  /// смена `@State` в покое — отдача кадра не позже 2 периодов в каждом из 5 раз (на 120 Гц это ≤ 17 мс).
  @MainActor func testIdleWakeupsAndStateSubmissionLatency() async throws {
    try await requireLiveLink()
    let switches = Switches()
    let (window, scene, loop) = try await onScreen { $0.setContent(Sleeper(switches: switches, png: Data())) }
    defer { withExtendedLifetime(scene) { loop.stop() }; window.isHidden = true }
    try await Task.sleep(for: .milliseconds(200))
    let half = try await callbacks(loop, over: 500)
    let idle = try await callbacks(loop, over: 500) + half
    print("idle wakeups \(idle)/s")
    XCTAssertLessThanOrEqual(half, 2, "0.2 с покоя — цикл не уснул")
    XCTAssertLessThanOrEqual(idle, 4)

    let period = 1 / Double(UIScreen.main.maximumFramesPerSecond)
    var latencies: [Double] = []
    for _ in 0..<5 {
      try await assertAsleep(loop, "перед сменой @State")
      let p0 = loop.stats.presentedCount
      let t0 = await Task { @UIActor in
        let t = CACurrentMediaTime()
        switches.on?.wrappedValue.toggle()
        return t
      }.value
      guard await submission(after: p0, loop) else { return XCTFail("после смены @State нет отдачи кадра за 0.5 с") }
      latencies.append(loop.stats.lastFrameTime - t0)
      try await Task.sleep(for: .milliseconds(100))   // снова уснуть: 4 пустых колбэка
    }
    latencies.sort()
    let median = latencies[2]
    print(String(format: "state submission latency %.1f ms (median of 5, max %.1f ms, frame %.1f ms)", median * 1000,
                 latencies[4] * 1000, period * 1000))
    if ProcessInfo.processInfo.isLowPowerModeEnabled {
      print("skipped assert: Low Power Mode")   // ProMotion-iPhone держит 60 Гц, а maximumFramesPerSecond — 120
    } else {
      XCTAssertLessThanOrEqual(latencies[4], 2 * period, "отдача кадра после смены @State в покое позже 2 периодов")
    }
  }

  /// Смещение скролла с main будит уснувший цикл: отдача кадра без UIActor (scrollDidChange не зовём)
  /// не позже 2 периодов + 4 мс.
  @MainActor func testScrollOffsetFromMainSubmitsAndWakesSleepingLoop() async throws {
    try await requireLiveLink()
    let switches = Switches()
    let (window, scene, loop) = try await onScreen { $0.setContent(Sleeper(switches: switches, png: Data())) }
    defer { withExtendedLifetime(scene) { loop.stop() }; window.isHidden = true }
    try await Task.sleep(for: .milliseconds(200))
    guard let id = scene.source.scrolls.first?.id else { return XCTFail("в snapshot'е нет скролла") }
    for k in 1...3 {
      try await assertAsleep(loop, "перед записью смещения")
      let p0 = loop.stats.presentedCount
      let t0 = CACurrentMediaTime()
      scene.source.scrollOffsets.set(id, SIMD2(0, Double(k) * 50))
      guard await submission(after: p0, loop) else { return XCTFail("после смещения скролла нет отдачи кадра за 0.5 с") }
      XCTAssertLessThanOrEqual(loop.stats.lastFrameTime - t0, 2 / Double(UIScreen.main.maximumFramesPerSecond) + 0.004,
                               "отдача кадра после скролла позже 2 периодов + 4 мс")
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  /// Декод картинки будит цикл для следующей отдачи (сначала кадр без неё, затем с ней);
  /// после двух отдач цикл снова засыпает. Счётчик не доказывает видимость картинки.
  @MainActor func testDecodedImageSubmitsAndLoopSleepsAgain() async throws {
    try await requireLiveLink()
    let switches = Switches()
    let png = bigPNG()
    let (window, scene, loop) = try await onScreen { $0.setContent(Sleeper(switches: switches, png: png)) }
    defer { withExtendedLifetime(scene) { loop.stop() }; window.isHidden = true }
    try await Task.sleep(for: .milliseconds(200))
    try await assertAsleep(loop, "до картинки")
    let p0 = loop.stats.presentedCount
    await Task { @UIActor in switches.image?.wrappedValue = true }.value
    let t0 = CACurrentMediaTime()
    guard await submission(after: p0 + 1, loop, limit: 3) else { return XCTFail("после включения картинки нет двух отдач за 3 с") }
    print(String(format: "decode submission in %.0f ms", (loop.stats.lastFrameTime - t0) * 1000))
    try await Task.sleep(for: .milliseconds(200))
    try await assertAsleep(loop, "после картинки")
  }

  /// Анимация 0.3 с после сна отдаёт кадры с частотой эталонного display link'а — не реже 0.8 его тиков на
  /// устройстве (первый кадр ждёт пробуждения), 0.5 на симуляторе (там CAMetalDisplayLink и бодрый даёт ≈ 0.7–0.8
  /// эталона); после неё цикл засыпает.
  @MainActor func testAnimationSubmitsAtFullRateThenLoopSleeps() async throws {
    try await requireLiveLink()
    let switches = Switches()
    let (window, scene, loop) = try await onScreen { $0.setContent(Sleeper(switches: switches, png: Data())) }
    let links = LinkCounter()
    let link = CADisplayLink(target: links, selector: #selector(LinkCounter.tick))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    defer { link.invalidate(); withExtendedLifetime(scene) { loop.stop() }; window.isHidden = true }
    try await Task.sleep(for: .milliseconds(200))
    try await assertAsleep(loop, "до анимации")
    let (p0, l0) = (loop.stats.presentedCount, links.ticks)
    await Task { @UIActor in withAnimation(.linear(duration: 0.3)) { switches.on?.wrappedValue = true } }.value
    try await Task.sleep(for: .milliseconds(300))
    let (p1, l1) = (loop.stats.presentedCount, links.ticks)
    print("animation submissions \(p1 - p0), reference ticks \(l1 - l0)")
    #if targetEnvironment(simulator)
    XCTAssertGreaterThanOrEqual(Double(p1 - p0), 0.5 * Double(l1 - l0), "отдача кадров анимации после сна реже display link'а")
    #else
    XCTAssertGreaterThanOrEqual(Double(p1 - p0), 0.8 * Double(l1 - l0), "отдача кадров анимации после сна реже display link'а")
    #endif
    try await Task.sleep(for: .milliseconds(150))
    try await assertAsleep(loop, "после анимации")
  }

  /// Решение 4 плана 23: в фоне колбэков нет даже при смене `@State`; после возврата из `didEnterBackground` ни один кадр
  /// не уходит на GPU (барьер, M1 ревью Task 4) — и шедший на анимации тоже.
  /// На возврате проверяем новую отдачу, не свежесть пикселей.
  @MainActor func testBackgroundSuspendsSubmissionAndForegroundSubmits() async throws {
    try await requireLiveLink()
    let switches = Switches()
    let (window, scene, loop) = try await onScreen { $0.setContent(Sleeper(switches: switches, png: Data())) }
    defer { withExtendedLifetime(scene) { loop.stop() }; window.isHidden = true }
    try await Task.sleep(for: .milliseconds(200))
    // Цикл бодрствует (идёт анимация) — фон обязан остановить и его.
    await Task { @UIActor in withAnimation(.linear(duration: 1)) { switches.on?.wrappedValue = true } }.value
    try await Task.sleep(for: .milliseconds(50))
    let windowScene = window.windowScene
    NotificationCenter.default.post(name: windowScene == nil ? UIApplication.didEnterBackgroundNotification
                                    : UIScene.didEnterBackgroundNotification, object: windowScene)
    let p0 = loop.stats.presentedCount   // барьер: счёт кадров окончательный сразу
    try await Task.sleep(for: .milliseconds(50))   // колбэк, заставший флаг, ставит паузу
    let c0 = loop.stats.callbackCount
    await Task { @UIActor in switches.on?.wrappedValue = false }.value
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(loop.stats.callbackCount - c0, 0, "колбэки в фоне")
    XCTAssertEqual(loop.stats.presentedCount - p0, 0, "отдача кадров в фоне")
    NotificationCenter.default.post(name: windowScene == nil ? UIApplication.willEnterForegroundNotification
                                    : UIScene.willEnterForegroundNotification, object: windowScene)
    let submitted = await submission(after: p0, loop, limit: 0.2)
    XCTAssertTrue(submitted, "после возврата из фона нет отдачи кадра за 0.2 с")
  }
}
#endif

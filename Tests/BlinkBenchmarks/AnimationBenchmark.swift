import XCTest
@testable import Blink

/// Часы сцены, которые двигает бенчмарк (класс: UIActor-замыкание clock — Sendable, var не захватить).
@UIActor private final class BenchClock { var now = 0.0 }

/// Квадрат с вечными keyframe-дорожками всех видов (план 20): смещение (cubic), масштаб (spring + linear), поворот,
/// opacity (linear + move) — три записи на обёртку.
private struct Pulse: View {
  var body: some View {
    Rectangle(fill: .white).frame(width: 8, height: 8)
      .keyframeAnimator(trigger: 0, repeating: true) {
        KeyframeTrack(.offsetY) {
          CubicKeyframe(-20, duration: 0.4)
          CubicKeyframe(0, duration: 0.4)
        }
        KeyframeTrack(.scale) {
          SpringKeyframe(1.3, duration: 0.5)
          LinearKeyframe(1, duration: 0.3)
        }
        KeyframeTrack(.rotation) {
          LinearKeyframe(15, duration: 0.4)
          LinearKeyframe(0, duration: 0.4)
        }
        KeyframeTrack(.opacity) {
          LinearKeyframe(0.5, duration: 0.4)
          MoveKeyframe(1)
        }
      }
  }
}

/// Счётчик сборок содержимого `TimelineView` (класс: запись в него не будит дерево и не аллоцирует).
@UIActor private final class BuildCount { var n = 0 }

/// План 22: лента как чат (List, 60 строк текста) и кольцо прогресса в `TimelineView(.animation)` — доля из
/// `context.time`, как кольцо кружка по часам видео.
private struct TimelineChat: View {
  let builds: BuildCount
  var body: some View {
    VStack(spacing: 0) {
      List(0..<60, estimatedRowHeight: 40) { Text("Сообщение \($0)") }
      TimelineView(.animation) { context in
        builds.n += 1
        return Circle().trim(from: 0, to: Float(context.time.truncatingRemainder(dividingBy: 1)))
          .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
          .frame(width: 40, height: 40)
      }
    }
  }
}

final class AnimationBenchmark: XCTestCase {
  static let viewport = SIMD2<Float>(393, 852)
  static let spring = Animation.spring(response: 4, dampingFraction: 0.3)   // за 300 кадров не оседает

  /// Спек §12: 2k анимаций — у каждой из 2000 ячеек сетки едут fill и opacity (4000 записей). Кадр UIActor = commit:
  /// tick всех записей + snapshot (layout не грязный). Часы — ровно 1/120 с на кадр.
  func testPaintAnimations2k() async {
    let (median, worst, allocs, entries, published) = await Task { @UIActor () -> (Double, Double, Int, Int, Bool) in
      let clock = BenchClock()
      let scene = Scene(viewport: Self.viewport, root: .vstack)
      scene.clock = { clock.now }
      let rows = GridScene.build(into: &scene.tree, root: scene.root, rows: 40, cols: 50)
      scene.commit()
      for h in rows {
        for cell in scene.tree.children(of: h) {
          var p = scene.tree.paint[Int(cell)]
          p.fill = RGBA(r: 1 - p.fill.r, g: 0.2, b: 1 - p.fill.b)
          p.opacity = 0.4
          scene.tree.setPaint(cell, p, animation: Self.spring, time: 0)
        }
      }
      let entries = scene.tree.animations.entries.count
      for _ in 0..<60 { clock.now += 1.0 / 120; scene.commit() }                  // прогрев
      var frames: [Double] = []
      frames.reserveCapacity(240)
      for _ in 0..<240 {
        clock.now += 1.0 / 120
        frames.append(ContinuousClock().measure { scene.commit() } / .seconds(1))
      }
      clock.now += 1.0 / 120
      var published = false
      let allocs = MallocCounter.mallocs { published = scene.commit() }
      frames.sort()
      return (frames[frames.count / 2], frames[frames.count - 1], allocs, entries, published)
    }.value
    print("anim 2k paint: \(entries) animations, frame median \(median * 1000) ms, max \(worst * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(entries, 4000)
    XCTAssertTrue(published, "кадр анимации не опубликовал snapshot")
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "кадр paint-анимаций аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.004, "anim 2k: UIActor > 4 ms на кадр")
    #endif
  }

  /// 200 рядов меняют ширину пружиной (minSize и maxSize — 400 записей): кадр = tick + relayout + snapshot.
  func testLayoutAnimations200() async {
    let (median, allocs, entries, published) = await Task { @UIActor () -> (Double, Int, Int, Bool) in
      let clock = BenchClock()
      let scene = Scene(viewport: Self.viewport, root: .vstack)
      scene.clock = { clock.now }
      var bars: [Int32] = []
      for _ in 0..<200 {
        let f = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 4), maxSize: SIMD2(100, 4)))
        let r = scene.tree.makeNode(.rect, paint: PaintProps(fill: .white))
        scene.tree.appendChild(f, to: scene.root); scene.tree.appendChild(r, to: f)
        bars.append(f)
      }
      scene.commit()
      for f in bars {
        scene.tree.setLayout(f, LayoutProps(minSize: SIMD2(300, 4), maxSize: SIMD2(300, 4)), animation: Self.spring, time: 0)
      }
      let entries = scene.tree.animations.entries.count
      for _ in 0..<60 { clock.now += 1.0 / 120; scene.commit() }
      var frames: [Double] = []
      frames.reserveCapacity(240)
      for _ in 0..<240 {
        clock.now += 1.0 / 120
        frames.append(ContinuousClock().measure { scene.commit() } / .seconds(1))
      }
      clock.now += 1.0 / 120
      var published = false
      let allocs = MallocCounter.mallocs { published = scene.commit() }
      frames.sort()
      return (frames[frames.count / 2], allocs, entries, published)
    }.value
    print("anim 200 layout: \(entries) animations, frame median \(median * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(entries, 400)
    XCTAssertTrue(published, "кадр layout-анимаций не опубликовал snapshot")
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "кадр layout-анимаций аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.004, "anim 200 layout: UIActor > 4 ms на кадр")
    #endif
  }

  /// План 20: 100 обёрток `.keyframeAnimator(repeating: true)` — 300 записей-таймлайнов. Кадр UIActor = commit: tick
  /// (таймлайн аллоцируется только на старте) + snapshot; 0 malloc в Release.
  func testKeyframes100() async {
    let (median, allocs, entries, published) = await Task { @UIActor () -> (Double, Int, Int, Bool) in
      let clock = BenchClock()
      let scene = Scene(viewport: Self.viewport)
      scene.clock = { clock.now }
      scene.setContent(VStack(spacing: 0) { ForEach(0..<100) { _ in Pulse() } })
      scene.commit()
      let entries = scene.tree.animations.entries.count
      for _ in 0..<60 { clock.now += 1.0 / 120; scene.commit() }                  // прогрев
      var frames: [Double] = []
      frames.reserveCapacity(240)
      for _ in 0..<240 {
        clock.now += 1.0 / 120
        frames.append(ContinuousClock().measure { scene.commit() } / .seconds(1))
      }
      clock.now += 1.0 / 120
      var published = false
      let allocs = MallocCounter.mallocs { published = scene.commit() }
      frames.sort()
      return (frames[frames.count / 2], allocs, entries, published)
    }.value
    print("keyframes 100 nodes: \(entries) animations, frame median \(median * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(entries, 300)
    XCTAssertTrue(published, "кадр keyframe-анимаций не опубликовал snapshot")
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "tick keyframe-анимаций аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.004, "keyframes 100: UIActor > 4 ms на кадр")
    #endif
  }

  /// Подпроект 8: у 2000 ячеек сетки едет трансформ (масштаб и поворот — одна запись на ячейку). Кадр UIActor = tick +
  /// snapshot с 2000 преобразований; кадр render thread = nextFrame (DisplayList + батчи) с ними же. Оба — 0 malloc в Release.
  func testTransformAnimations2k() async {
    let (median, allocs, renderMedian, renderAllocs, entries, transforms, published, rebuilt) = await Task { @UIActor () -> (Double, Int, Double, Int, Int, Int, Bool, Bool) in
      let clock = BenchClock()
      let scene = Scene(viewport: Self.viewport, root: .vstack)
      scene.clock = { clock.now }
      let rows = GridScene.build(into: &scene.tree, root: scene.root, rows: 40, cols: 50)
      scene.commit()
      for h in rows {
        for cell in scene.tree.children(of: h) {
          scene.tree.setTransform(cell, Transform2D(scale: SIMD2(0.6, 0.6), rotation: 0.8), animation: Self.spring, time: 0)
        }
      }
      let entries = scene.tree.animations.entries.count
      var frame = FrameBatches()
      let ctx = FrameContext(targetTime: 0)
      for _ in 0..<60 {                                                        // прогрев: ёмкости буферов обеих сторон
        clock.now += 1.0 / 120
        scene.commit()
        _ = scene.source.nextFrame(into: &frame, context: ctx)
      }
      var frames: [Double] = [], renders: [Double] = []
      frames.reserveCapacity(240); renders.reserveCapacity(240)
      for _ in 0..<240 {
        clock.now += 1.0 / 120
        frames.append(ContinuousClock().measure { scene.commit() } / .seconds(1))
        renders.append(ContinuousClock().measure { _ = scene.source.nextFrame(into: &frame, context: ctx) } / .seconds(1))
      }
      clock.now += 1.0 / 120
      var published = false
      let allocs = MallocCounter.mallocs { published = scene.commit() }
      var rebuilt = false
      let renderAllocs = MallocCounter.mallocs { rebuilt = scene.source.nextFrame(into: &frame, context: ctx) }
      frames.sort(); renders.sort()
      return (frames[frames.count / 2], allocs, renders[renders.count / 2], renderAllocs, entries,
              scene.source.snapshot.transforms.count, published, rebuilt)
    }.value
    print("anim 2k transform: \(entries) animations, \(transforms) transforms, UIActor frame median \(median * 1000) ms, allocs \(allocs); render nextFrame median \(renderMedian * 1000) ms, allocs \(renderAllocs) per frame")
    XCTAssertEqual(entries, 2000)
    XCTAssertEqual(transforms, 2001)
    XCTAssertTrue(published, "кадр анимации трансформов не опубликовал snapshot")
    XCTAssertTrue(rebuilt, "render thread не пересобрал кадр с преобразованиями")
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "кадр анимации трансформов аллоцирует на UIActor")
    XCTAssertEqual(renderAllocs, 0, "кадр с 2000 преобразований аллоцирует на render thread")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.004, "anim 2k transform: UIActor > 4 ms")
    XCTAssertLessThan(renderMedian, 0.003, "anim 2k transform: render > 3 ms")
    #endif
  }

  /// План 22: кадр с одной активной `TimelineView` — commit = пометка + пересборка кольца + layout + snapshot. Печать
  /// среднего времени и аллокаций на кадр; assert — содержимое собрано на каждом измеренном кадре (сломанная пометка
  /// дала бы тихие commit'ы и «хорошее» время), прочие asserts — прежние.
  func testTimelineFrame() async {
    let (mean, allocs, builds) = await Task { @UIActor () -> (Double, Int, Int) in
      let clock = BenchClock(), count = BuildCount()
      let scene = Scene(viewport: Self.viewport)
      scene.clock = { clock.now }
      scene.setContent(TimelineChat(builds: count))
      for _ in 0..<60 { clock.now += 1.0 / 120; scene.commit() }                  // прогрев
      let before = count.n
      var total = 0.0
      for _ in 0..<240 {
        clock.now += 1.0 / 120
        total += ContinuousClock().measure { scene.commit() } / .seconds(1)
      }
      let builds = count.n - before
      clock.now += 1.0 / 120
      let allocs = MallocCounter.mallocs { scene.commit() }
      return (total / 240, allocs, builds)
    }.value
    print("timeline frame: chat 60 rows + ring, commit mean \(mean * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(builds, 240, "содержимое TimelineView собиралось не на каждом измеренном кадре")
  }
}

/// Run the sleep and wake workload after the wall-clock benchmarks to keep their warm-up independent.
final class VsyncHopBenchmark: XCTestCase {
  /// План 23, решение 3: путь vsync → commit анимированной сцены без хоста. Этот тред — как render thread: `vsync(t)`,
  /// затем ждёт отметки commit'а под t и новой парковки потребителя; между кадрами 3 мс покоя — каждый кадр будит
  /// спящего, как на 60–120 Гц. Хоп идёт через два треда (этот и UIActor), поэтому аллокации — по всем тредам процесса,
  /// но только в окне кадра: от vsync до того, как потребитель после commit'а снова уснул (весь путь хопа: resume,
  /// commit, хвост commit'а, парковка); фоновый шум процесса в покое мимо счёта. Сам commit кадра paint-анимации не
  /// аллоцирует (`testPaintAnimations2k`), так что счёт — это хоп. Кадр, не дошедший до парковки за 2 с, — провал, а
  /// не зависание.
  func testVsyncHop() async {
    let scene = await Task { @UIActor () -> Scene in
      let scene = Scene(viewport: AnimationBenchmark.viewport, root: .vstack)
      scene.clock = { 0 }
      let rows = GridScene.build(into: &scene.tree, root: scene.root, rows: 4, cols: 5)
      scene.commit()
      for h in rows {
        for cell in scene.tree.children(of: h) {
          scene.tree.setPaint(cell, PaintProps(fill: .white, opacity: 0.4), animation: AnimationBenchmark.spring, time: 0)
        }
      }
      scene.commit()
      return scene
    }.value
    var t = 0.0
    /// Кадр: vsync под следующее время, ждать отметки commit'а и парковки потребителя; false — не дождались за 2 с.
    func frame() -> Bool {
      t += 1.0 / 120
      scene.vsync(t)
      let deadline = ContinuousClock.now + .seconds(2)
      while scene.source.committedFrameTime != t || !scene.isVsyncConsumerParked {
        if ContinuousClock.now > deadline { return false }
      }
      return true
    }
    var ok = true
    for _ in 0..<60 where ok { ok = frame() }                                         // прогрев
    var allocs = 0
    for _ in 0..<240 where ok {
      usleep(3000)
      allocs += MallocCounter.mallocs(allThreads: true) { ok = frame() }
    }
    XCTAssertTrue(ok, "кадр хопа не дошёл до парковки потребителя за 2 с")
    print(String(format: "vsync hop allocs %.2f/frame, hop avg %.1f µs max %.1f µs", Double(allocs) / 240,
                 scene.stats.average(.hop) * 1e6, scene.stats.maximum(.hop) * 1e6))
    #if !DEBUG
    XCTAssertLessThan(allocs, 240, "хоп vsync → UIActor аллоцирует на каждом кадре")   // Task на кадр дал бы 5 на кадр
    #endif
  }
}

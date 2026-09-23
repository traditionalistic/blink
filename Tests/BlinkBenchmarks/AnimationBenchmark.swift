import XCTest
@testable import Blink

/// Часы сцены, которые двигает бенчмарк (класс: UIActor-замыкание clock — Sendable, var не захватить).
@UIActor private final class BenchClock { var now = 0.0 }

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
}

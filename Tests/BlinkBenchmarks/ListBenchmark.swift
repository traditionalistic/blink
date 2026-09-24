import XCTest
import Foundation
import Metal
@testable import Blink

/// Спек §12: список 100k элементов при скролле. Строка — Equatable: сдвиг окна не пересчитывает body оставшихся строк.
struct BenchRow: View, Equatable {
  let i: Int
  var body: some View {
    HStack(spacing: 8) {
      Text("Row \(i)")
      Spacer()
      Text("\(i % 997)")
    }
    .padding(Insets(top: 6, leading: 12, bottom: 6, trailing: 12))
  }
}

struct BenchList: View {
  var body: some View { List(0..<100_000, estimatedRowHeight: 32) { BenchRow(i: $0) } }
}

/// Свободная функция: XCTestCase не Sendable, в Task { @UIActor } его не захватить.
private func seconds(_ body: () -> Void) -> Double {
  let t0 = ContinuousClock.now
  body()
  let d = (ContinuousClock.now - t0).components
  return Double(d.seconds) + Double(d.attoseconds) / 1e18
}

final class ListBenchmark: XCTestCase {
  /// UIActor: кадр прокрутки = новое смещение → commit (перенос смещения, сдвиг окна, новые строки, layout, snapshot).
  /// 30 pt за кадр (3600 pt/с при 120 Гц — быстрый флинг): почти на каждом кадре в окно въезжает строка.
  func testList100kScrollUIActor() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      let cold = seconds { scene.setContent(BenchList()); scene.commit() }
      let scroll = scene.tree.children(of: scene.root)[0]
      let list = scene.tree.children(of: scroll)[0]
      let id = scene.tree.scroll(scroll).id
      var y = 0.0
      for _ in 0..<60 { y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit() }   // прогрев
      var frames: [Double] = []
      var allocs: [Int] = []
      for k in 0..<240 {
        y += 30
        scene.scrollOffsets.set(id, SIMD2(0, y))
        if k % 8 == 0 {
          let n = MallocCounter.mallocs { scene.commit() }
          allocs.append(n)
        } else {
          frames.append(seconds { scene.commit() })
        }
      }
      // Тихий commit (правило): смещение не менялось — settle-проход, затем счёт. markListsNeedingRows идёт на
      // каждом commit'е (включая тихий), а общий assert «тихий commit — 0 malloc» сегодня проверен только на
      // сцене без списков (TreeBenchmark.testSceneCommitZeroMalloc).
      scene.commit()
      let quiet = MallocCounter.mallocs { _ = scene.commit() }
      XCTAssertEqual(quiet, 0, "тихий commit со списком аллоцирует")
      frames.sort()
      allocs.sort()
      let median = frames[frames.count / 2], worst = frames[frames.count - 1]
      let l = scene.tree.list(list)
      print("list 100k scroll: cold \(cold * 1000) ms, frame median \(median * 1000) ms, max \(worst * 1000) ms, allocs median \(allocs[allocs.count / 2]) per frame, quiet commit allocs \(quiet), window \(l.built) rows from \(l.first), nodes \(scene.tree.count)")
      XCTAssertEqual(l.heights.count, 100_000)
      XCTAssertGreaterThan(l.first, 200)                                   // уехали на 9000 pt
      XCTAssertLessThan(scene.tree.count, 1000, "окно List не ограничено")
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(median, 0.004, "list 100k: UIActor > 4 ms на кадр прокрутки")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// Подпроект 7: тот же скролл с включённой accessibility — snapshot собирает записи строк окна. resolve — то, что main
  /// делает при пересборке элементов (не чаще раза в AccessibilityTuning.rebuildInterval): бюджет main ≤ 1 мс.
  func testList100kScrollAccessibility() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.enableAccessibility()
      scene.setContent(BenchList())
      scene.commit()
      let id = scene.tree.scroll(scene.tree.children(of: scene.root)[0]).id
      var y = 0.0
      for _ in 0..<60 { y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit() }   // прогрев
      var frames: [Double] = [], resolves: [Double] = []
      for _ in 0..<240 {
        y += 30
        scene.scrollOffsets.set(id, SIMD2(0, y))
        frames.append(seconds { scene.commit() })
        let items = scene.source.snapshot.accessibility
        resolves.append(seconds { _ = FrameSnapshot.AccessibilityItem.resolve(items) })
      }
      scene.commit()
      let quiet = MallocCounter.mallocs { _ = scene.commit() }
      XCTAssertEqual(quiet, 0, "тихий commit с accessibility аллоцирует")
      frames.sort(); resolves.sort()
      let items = scene.source.snapshot.accessibility
      let elements = FrameSnapshot.AccessibilityItem.resolve(items).count
      let median = frames[frames.count / 2], resolve = resolves[resolves.count / 2]
      print("list 100k a11y: frame median \(median * 1000) ms, resolve median \(resolve * 1000) ms, \(items.count) items, \(elements) elements, quiet commit allocs \(quiet)")
      XCTAssertGreaterThan(elements, 20)
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(median, 0.004, "list 100k a11y: UIActor > 4 ms на кадр прокрутки")
      XCTAssertLessThan(resolve, 0.001, "list 100k a11y: resolve > 1 ms (бюджет main)")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// Render thread: кадр после commit'а (новый snapshot) и кадр «только offset» (UIActor не успел: тот же snapshot,
  /// новый сдвиг). Последний — 0 malloc в Release: сдвиги в переиспользуемом буфере, глифы строк за краем уже
  /// размещены prefetch'ем.
  func testList100kScrollRenderSide() throws {
    let ctx = try MetalContext.make()
    let renderer = try Renderer(context: ctx)
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.setContent(BenchList())
      scene.commit()
      let id = scene.tree.scroll(scene.tree.children(of: scene.root)[0]).id
      var frame = FrameBatches()
      let fc = FrameContext(targetTime: 0, scale: 3, glyphs: renderer.glyphs, images: renderer.images)
      var y = 0.0
      for _ in 0..<60 {                                                      // прогрев: глифы в атласе, capacity буферов
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit()
        _ = scene.source.nextFrame(into: &frame, context: fc)
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y))
        _ = scene.source.nextFrame(into: &frame, context: fc)
      }
      var afterCommit: [Double] = [], offsetOnly: [Double] = []
      for _ in 0..<120 {
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit()
        afterCommit.append(seconds { _ = scene.source.nextFrame(into: &frame, context: fc) })
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y))
        offsetOnly.append(seconds { _ = scene.source.nextFrame(into: &frame, context: fc) })
      }
      y += 30; scene.scrollOffsets.set(id, SIMD2(0, y))
      let allocs = MallocCounter.mallocs { _ = scene.source.nextFrame(into: &frame, context: fc) }
      afterCommit.sort(); offsetOnly.sort()
      let commitMedian = afterCommit[afterCommit.count / 2], offsetMedian = offsetOnly[offsetOnly.count / 2]
      print("list 100k render: nextFrame after commit median \(commitMedian * 1000) ms, offset-only median \(offsetMedian * 1000) ms, allocs \(allocs) per offset-only frame, quads \(frame.quads.count)")
      XCTAssertGreaterThan(frame.quads.count, 100)                          // строки на экране есть
      #if !DEBUG
      XCTAssertEqual(allocs, 0, "кадр «только offset» аллоцирует на render thread")
      #endif
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(commitMedian, 0.003, "list 100k: render thread > 3 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }
}

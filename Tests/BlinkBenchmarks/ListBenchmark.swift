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

/// Та же строка, но текст — из @Observable-элемента (решение 7 плана 24): body строки читает модель.
struct ObservableBenchRow: View, Equatable {
  let item: BenchItem
  nonisolated static func == (a: Self, b: Self) -> Bool { a.item === b.item }
  var body: some View {
    HStack(spacing: 8) {
      Text(item.title)
      Spacer()
      Text("\(item.count % 997)")
    }
    .padding(Insets(top: 6, leading: 12, bottom: 6, trailing: 12))
  }
}

struct ObservableBenchList: View {
  let items: [BenchItem]
  var body: some View { List(0..<items.count, estimatedRowHeight: 32) { ObservableBenchRow(item: items[$0]) } }
}

/// Строка ленты для анимированной вставки (решение 1 плана 19): переход — самый внешний модификатор.
private struct FadeLine: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: id % 2 == 0 ? 30 : 50).transition(.opacity) }
}

private struct AnimatedFeed: View {
  var ids: [Int]
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 40) { FadeLine(id: $0) }.defaultScrollAnchor(.bottom)
  }
}

/// Часы сцены бенчмарка (класс: UIActor-замыкание clock — Sendable, var не захватить).
@UIActor private final class ListClock { var now = 0.0 }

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

  /// Решение 7 плана 24: скролл, как у list 100k, строки читают @Observable-модель — цена подписки въезжающих строк.
  func testList100kObservableRowsScroll() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let items = (0..<100_000).map(BenchItem.init)
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.setContent(ObservableBenchList(items: items)); scene.commit()
      let scroll = scene.tree.children(of: scene.root)[0]
      let id = scene.tree.scroll(scroll).id
      var y = 0.0
      for _ in 0..<60 { y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit() }   // прогрев
      var allocs: [Int] = []
      for k in 0..<240 {
        y += 30
        scene.scrollOffsets.set(id, SIMD2(0, y))
        if k % 8 == 0 { allocs.append(MallocCounter.mallocs { scene.commit() }) } else { scene.commit() }
      }
      allocs.sort()
      print("list 100k observable rows scroll allocs \(allocs[allocs.count / 2])/frame")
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

  /// Подпроект 19 (решение 1): дописка одной строки под анимацией в List 1k, прижатый к низу у низа, — build
  /// (`setContent` под `withAnimation`: множества вставки, переход строки, записи FLIP окна) + commit (layout, FLIP окна,
  /// snapshot). Только печать, без assert'а времени и аллокаций; между замерами часы уходят на 1 с — каждая дописка
  /// стартует с покоя. Проверяется лишь, что путь анимированный: строки окна после дописки едут.
  func testListInsertAnimated() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let clock = ListClock()
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.clock = { clock.now }
      var ids = Array(0..<1000)
      scene.setContent(AnimatedFeed(ids: ids))
      for _ in 0..<6 { scene.commit() }
      var times: [Double] = [], allocs: [Int] = []
      var sliding = 0
      for k in 0..<42 {
        ids.append(1000 + k)
        let feed = AnimatedFeed(ids: ids)
        let insert = { withAnimation(.linear(duration: 0.3)) { scene.setContent(feed) }; scene.commit() }
        if k % 2 == 0 { times.append(seconds(insert)) } else { allocs.append(MallocCounter.mallocs(in: insert)) }
        let list = scene.tree.children(of: scene.tree.children(of: scene.root)[0])[0]
        sliding = scene.tree.children(of: list).filter { scene.tree.offsets[Int($0)].y != 0 }.count
        clock.now += 1
        for _ in 0..<3 { scene.commit() }                                   // анимации доехали
      }
      times.sort(); allocs.sort()
      let median = times[times.count / 2], worst = times[times.count - 1]
      print("list insert animated: build+layout+snapshot median \(median * 1000) ms, max \(worst * 1000) ms, allocs median \(allocs[allocs.count / 2]) per insert, rows sliding \(sliding)")
      XCTAssertGreaterThan(sliding, 10, "дописка под анимацией не сдвинула строки окна — бенчмарк мерит не тот путь")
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

/// Счётчик вызовов наблюдателей бенчмарка ленты.
@UIActor private final class ObserverCalls { var visibility = 0, truncation = 0 }

/// Лента решения 7 плана 21: медиа-заглушка и описание в две строки; `calls` — с наблюдателями видимости и усечения.
private struct ObservedFeed: View {
  let calls: ObserverCalls?
  var body: some View {
    ScrollView {
      VStack(spacing: 8) {
        ForEach(0..<20) { i in
          if let calls {
            Rectangle(fill: .white).frame(height: 200).onScrollVisibilityChange { _ in calls.visibility += 1 }
            Text("Row \(i) " + String(repeating: "word ", count: 30)).lineLimit(2)
              .onTruncationChange { _ in calls.truncation += 1 }
          } else {
            Rectangle(fill: .white).frame(height: 200)
            Text("Row \(i) " + String(repeating: "word ", count: 30)).lineLimit(2)
          }
        }
      }
    }
  }
}

extension ListBenchmark {
  /// Решение 7 плана 21: наблюдатели видимости и усечения не аллоцируют — тихий commit 0, кадр прокрутки (видимость
  /// строк меняется) — столько же, сколько у той же ленты без наблюдателей.
  func testFeedObserversAllocations() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      /// Худший по аллокациям кадр прокрутки после прогрева и тихий commit в конце.
      @UIActor func run(_ calls: ObserverCalls?) -> (frame: Int, quiet: Int) {
        let scene = Scene(viewport: SIMD2(393, 852))
        scene.setContent(ObservedFeed(calls: calls)); scene.commit()
        let id = scene.tree.scroll(scene.tree.children(of: scene.root)[0]).id
        var y = 0.0
        for _ in 0..<30 { y += 37; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit() }   // прогрев ёмкостей
        var worst = 0
        for k in 0..<30 {
          y += k % 2 == 0 ? -111 : 148          // туда-обратно: строки пересекают порог и в обе стороны
          scene.scrollOffsets.set(id, SIMD2(0, y))
          worst = max(worst, MallocCounter.mallocs { scene.commit() })
        }
        scene.commit()
        return (worst, MallocCounter.mallocs { _ = scene.commit() })
      }
      let calls = ObserverCalls()
      let observed = run(calls), plain = run(nil)
      print("feed observers: quiet commit allocs \(observed.quiet), scroll frame allocs max \(observed.frame) "
            + "(without observers \(plain.frame)), visibility calls \(calls.visibility), truncation calls \(calls.truncation)")
      XCTAssertEqual(observed.quiet, 0, "тихий commit с наблюдателями аллоцирует")
      #if !DEBUG
      XCTAssertEqual(observed.frame, plain.frame, "наблюдатели аллоцируют на кадре прокрутки")   // Debug: generic без специализации
      #endif
      XCTAssertGreaterThan(calls.visibility, 30, "видимость не менялась — кадры мерили вхолостую")
      XCTAssertEqual(calls.truncation, 20)
      sem.signal()
    }
    sem.wait()
  }
}

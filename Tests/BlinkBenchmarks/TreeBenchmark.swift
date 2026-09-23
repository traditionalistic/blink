import XCTest
@testable import Blink

/// 40 рядов × 50 ячеек = 2000 листьев + 81 контейнер. Зеркало TreeDemo в Demo/Sources.
enum GridScene {
  static func build(into t: inout RenderTree, root: Int32, rows: Int, cols: Int) -> [Int32] {
    var hs: [Int32] = []
    for r in 0..<rows {
      let row = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 18), maxSize: SIMD2(.infinity, 18)))
      let h = t.makeNode(.hstack, layout: LayoutProps(spacing: 2))
      t.appendChild(row, to: root); t.appendChild(h, to: row)
      for c in 0..<cols {
        let cell = t.makeNode(.rect, layout: LayoutProps(flexGrow: 1),
                              paint: PaintProps(fill: RGBA(r: 0.3 + Float(c) / Float(cols * 2), g: 0.5, b: 0.2 + Float(r) / Float(rows * 2)),
                                                radii: c % 4 == 0 ? SIMD4(repeating: 3) : .zero))
        t.appendChild(cell, to: h)
      }
      hs.append(h)
    }
    return hs
  }

  /// Меняет spacing каждого ряда → relayout всех рядов, snapshot всех ячеек.
  static func wobble(_ t: inout RenderTree, rows: [Int32], phase: Float) {
    for (i, row) in rows.enumerated() {
      var p = t.modelLayout(row)   // модель, не presentation: с идущей анимацией сеттер сравнивает с ней
      p.spacing = 2 + 2 * sin(phase + Float(i) * 0.3)
      t.setLayout(row, p)
    }
  }
}

final class TreeBenchmark: XCTestCase {
  static let viewport = SIMD2<Float>(393, 852)

  private func makeGrid() -> (t: RenderTree, root: Int32, rows: [Int32]) {
    var t = RenderTree()
    let root = t.makeNode(.vstack)
    let rows = GridScene.build(into: &t, root: root, rows: 40, cols: 50)
    return (t, root, rows)
  }

  /// Медиана 30 прогонов в секундах.
  private func median(_ body: () -> Void) -> Double {
    var xs: [Double] = []
    for _ in 0..<30 {
      let t0 = ContinuousClock.now
      body()
      let d = (ContinuousClock.now - t0).components
      xs.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
    }
    return xs.sorted()[15]
  }

  /// while, а не `for i in 0..<n`: в Debug for-in по Range зовёт read-корутину `Collection.subscript`
  /// неспециализированно, и её кадр — malloc на итерацию. Счётчик это честно видит, но мерить надо не его.
  func testMallocCounterSeesGrowth() {
    var a = ContiguousArray<Int>(); a.reserveCapacity(1000)
    a.append(0); a.removeAll(keepingCapacity: true)   // прогрев witness-таблиц append/removeAll
    XCTAssertEqual(MallocCounter.mallocs { var i = 0; while i < 1000 { a.append(i); i += 1 } }, 0)
    var b = ContiguousArray<Int>()
    XCTAssertGreaterThan(MallocCounter.mallocs { var i = 0; while i < 100_000 { b.append(i); i += 1 } }, 0)
  }

  func testLayout2kFromScratchAndRelayoutDirtyRows() {
    var (t, root, rows) = makeGrid()
    let scratch = median {
      for i in 0..<t.nodes.count { t.nodes[i].flags = .needsLayout }   // всё грязное, кэш невалиден
      t.layout(root: root, constraints: .tight(Self.viewport))
    }
    var phase: Float = 0
    let relayout = median {
      phase += 0.1
      GridScene.wobble(&t, rows: rows, phase: phase)
      t.layout(root: root, constraints: .tight(Self.viewport))
    }
    print("layout 2k: from scratch \(scratch * 1000) ms, relayout 40 rows \(relayout * 1000) ms")
    XCTAssertEqual(t.count, 2081)
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(relayout, 0.001, "relayout 2k > 1 ms")
    #endif
  }

  func testSnapshotAndDisplayList2k() {
    var (t, root, _) = makeGrid()
    t.layout(root: root, constraints: .tight(Self.viewport))
    var s = FrameSnapshot(), list = DisplayList(), frame = FrameBatches()
    SnapshotBuilder.build(t, root: root, viewport: Self.viewport, into: &s)          // прогрев capacity
    DisplayListBuilder.build(s, into: &list); BatchBuilder.build(list, into: &frame)
    let snap = median { SnapshotBuilder.build(t, root: root, viewport: Self.viewport, into: &s) }
    let dl = median { DisplayListBuilder.build(s, into: &list); BatchBuilder.build(list, into: &frame) }
    print("snapshot 2k: \(snap * 1000) ms, display list + batches 2k: \(dl * 1000) ms")
    XCTAssertEqual(s.ops.count, 2000)
    XCTAssertEqual(frame.rects.count, 2000)
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(snap, 0.0005, "snapshot 2k > 0.5 ms")
    XCTAssertLessThan(dl, 0.0005, "display list 2k > 0.5 ms")
    #endif
  }

  /// Спек §4/§12: 0 malloc за кадр после прогрева. Грязный кадр целиком —
  /// relayout 40 рядов → snapshot 2k → display list → batches.
  func testDirtyFrameZeroMalloc() {
    var (t, root, rows) = makeGrid()
    var s = FrameSnapshot(), list = DisplayList(), batches = FrameBatches()
    var phase: Float = 0
    // Два прогона, а не один: первый даёт capacity, второй — первый reset НЕпустых буферов, и только он
    // инстанцирует witness-таблицы уничтожения элементов (в Debug они ленивые, разовая пачка malloc'ов).
    for _ in 0..<2 {
      phase += 1
      GridScene.wobble(&t, rows: rows, phase: phase)
      t.layout(root: root, constraints: .tight(Self.viewport))
      SnapshotBuilder.build(t, root: root, viewport: Self.viewport, into: &s)
      DisplayListBuilder.build(s, into: &list)
      BatchBuilder.build(list, into: &batches)
    }
    GridScene.wobble(&t, rows: rows, phase: 3)
    let ui = MallocCounter.mallocs {
      t.layout(root: root, constraints: .tight(Self.viewport))
      SnapshotBuilder.build(t, root: root, viewport: Self.viewport, into: &s)
    }
    XCTAssertEqual(ui, 0, "layout + snapshot аллоцируют после прогрева")
    // Счёт — в локальную переменную, а не внутрь autoclosure XCTAssertEqual: там замыкание счётчика боксит
    // захваченные list/batches, и первый в процессе такой замер видит эти боксы (7 и 11 malloc'ов) как свои.
    // Тот же приём, что в testSceneCommitZeroMalloc ниже.
    let displayListMallocs = MallocCounter.mallocs { DisplayListBuilder.build(s, into: &list) }
    XCTAssertEqual(displayListMallocs, 0, "display list аллоцирует после прогрева")
    // ponytail: batches ассертятся только в Release. В Debug BatchBuilder.build даёт ~9927 malloc'ов, и это не
    // его аллокации: при -Onone кадр witness-корутины `Collection.subscript` стоит один malloc на элемент, а
    // BatchBuilder.swift ходит по данным через for-in (строки 54, 63-67, 73, 81) и зовёт `batches.last` из
    // дефолтной реализации BidirectionalCollection (строка 102). Это код подпроекта 1, переписывать его ради
    // Debug-числа не стали; BENCH гоняет Release, где счётчик = 0.
    #if DEBUG
    BatchBuilder.build(list, into: &batches)
    #else
    let batchMallocs = MallocCounter.mallocs { BatchBuilder.build(list, into: &batches) }
    XCTAssertEqual(batchMallocs, 0, "batches аллоцируют после прогрева")
    #endif
    XCTAssertEqual(s.ops.count, 2000)
    XCTAssertEqual(batches.rects.count, 2000)
  }

  /// Тот же кадр через Scene.commit на UIActor: Mutex, signposts, статистика — тоже без malloc.
  /// Три прогревочных commit'а: у Scene два snapshot-буфера по очереди, и каждому нужен и первый (пустой)
  /// reset, и второй — по непустому буферу (см. testDirtyFrameZeroMalloc).
  /// Результат commit'а забираем в локальную переменную (замыкание счётчика non-escaping, аллокаций не даёт):
  /// без него регрессия, превратившая грязный путь в no-op, тоже показала бы 0 malloc'ов.
  func testSceneCommitZeroMalloc() async {
    let (dirty, published, quiet, republished) = await Task { @UIActor () -> (Int, Bool, Int, Bool) in
      let scene = Scene(viewport: Self.viewport, root: .vstack)
      let rows = GridScene.build(into: &scene.tree, root: scene.root, rows: 40, cols: 50)
      var phase: Float = 0
      for _ in 0..<3 {
        phase += 1
        GridScene.wobble(&scene.tree, rows: rows, phase: phase)
        scene.commit()
      }
      GridScene.wobble(&scene.tree, rows: rows, phase: 4)
      var published = false, republished = true
      let dirty = MallocCounter.mallocs { published = scene.commit() }
      let quiet = MallocCounter.mallocs { republished = scene.commit() }
      return (dirty, published, quiet, republished)
    }.value
    XCTAssertEqual(dirty, 0, "Scene.commit с изменениями аллоцирует")
    XCTAssertTrue(published, "Scene.commit с изменениями не опубликовал кадр")
    XCTAssertEqual(quiet, 0, "Scene.commit без изменений аллоцирует")
    XCTAssertFalse(republished, "Scene.commit без изменений опубликовал кадр")
  }
}

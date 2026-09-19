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
      var p = t.layout[Int(row)]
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

  /// Спек §4/§12: 0 malloc за кадр после прогрева. Грязный кадр = relayout 40 рядов + snapshot 2k.
  func testDirtyFrameZeroMalloc() {
    var (t, root, rows) = makeGrid()
    var s = FrameSnapshot()
    var phase: Float = 0
    // Два прогона, а не один: первый даёт capacity, второй — первый reset НЕпустого snapshot'а, и только он
    // инстанцирует witness-таблицы уничтожения элементов (в Debug они ленивые, разовая пачка malloc'ов).
    for _ in 0..<2 {
      phase += 1
      GridScene.wobble(&t, rows: rows, phase: phase)
      t.layout(root: root, constraints: .tight(Self.viewport))
      SnapshotBuilder.build(t, root: root, viewport: Self.viewport, into: &s)
    }
    GridScene.wobble(&t, rows: rows, phase: 3)
    let n = MallocCounter.mallocs {
      t.layout(root: root, constraints: .tight(Self.viewport))
      SnapshotBuilder.build(t, root: root, viewport: Self.viewport, into: &s)
    }
    XCTAssertEqual(n, 0, "layout + snapshot аллоцируют после прогрева")
    XCTAssertEqual(s.ops.count, 2000)
  }

  /// Тот же кадр через Scene.commit на UIActor: Mutex, signposts, статистика — тоже без malloc.
  /// Три прогревочных commit'а: у Scene два snapshot-буфера по очереди, и каждому нужен и первый (пустой)
  /// reset, и второй — по непустому буферу (см. testDirtyFrameZeroMalloc).
  func testSceneCommitZeroMalloc() async {
    let (dirty, quiet) = await Task { @UIActor () -> (Int, Int) in
      let scene = Scene(viewport: Self.viewport, root: .vstack)
      let rows = GridScene.build(into: &scene.tree, root: scene.root, rows: 40, cols: 50)
      var phase: Float = 0
      for _ in 0..<3 {
        phase += 1
        GridScene.wobble(&scene.tree, rows: rows, phase: phase)
        scene.commit()
      }
      GridScene.wobble(&scene.tree, rows: rows, phase: 4)
      let dirty = MallocCounter.mallocs { scene.commit() }
      let quiet = MallocCounter.mallocs { scene.commit() }
      return (dirty, quiet)
    }.value
    XCTAssertEqual(dirty, 0, "Scene.commit с изменениями аллоцирует")
    XCTAssertEqual(quiet, 0, "Scene.commit без изменений аллоцирует")
  }
}

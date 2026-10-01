import XCTest
import Foundation
import Observation
@testable import Blink

/// Зеркало GridScene/TreeDemo декларативно: VStack → 40 × HStack.frame(height: 18) → 50 × Rectangle.flexGrow(1).
/// frame-обёртка на ячейку (решение 7) + корневая нода Scene.
struct BenchGrid: View {
  var phase: Float
  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<40) { r in
        HStack(spacing: 2 + 2 * sin(phase * 2 + Float(r) * 0.3)) {
          ForEach(0..<50) { c in
            Rectangle(fill: RGBA(r: 0.3 + Float(c) / 100, g: 0.5, b: 0.2 + Float(r) / 80),
                      radii: c % 4 == 0 ? SIMD4(repeating: 3) : .zero)
              .flexGrow(1)
          }
        }
        .frame(height: 18)
      }
    }
  }
}

/// 2000 composite-ячеек с @State: точечный rebuild одной ячейки.
/// Каждый вызов body кладёт свой Binding в реестр — счётчик пересборок.
struct Cell: View {
  @State fileprivate var on = false
  var body: some View {
    CellRegistry.bindings.append($on)
    return Rectangle(fill: on ? RGBA(r: 0, g: 1, b: 0) : RGBA(r: 1, g: 0, b: 0)).flexGrow(1)
  }
}

@UIActor enum CellRegistry {
  static var bindings: [Binding<Bool>] = []
}

struct CellGrid: View {
  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<40) { _ in HStack(spacing: 2) { ForEach(0..<50) { _ in Cell() } }.frame(height: 18) }
    }
  }
}

/// Элемент данных ячейки для бенчей @Observable (решение 7 плана 24).
@UIActor @Observable final class BenchItem {
  var count = 0
  let title: String
  init(_ i: Int) { title = "Row \(i)" }
}

/// Ячейка, читающая count своего элемента; каждый вызов body — в счётчик.
struct ObservableCell: View {
  let item: BenchItem
  var body: some View {
    ObservableRegistry.calls += 1
    return Rectangle(fill: item.count % 2 == 0 ? RGBA(r: 0, g: 1, b: 0) : RGBA(r: 1, g: 0, b: 0)).flexGrow(1)
  }
}

@UIActor enum ObservableRegistry {
  static var calls = 0
}

struct ObservableGrid: View {
  let items: [BenchItem]
  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<40) { r in
        HStack(spacing: 2) { ForEach(0..<50) { c in ObservableCell(item: items[r * 50 + c]) } }.frame(height: 18)
      }
    }
  }
}

struct PlainDot: View, Equatable {
  let i: Int
  var body: some View { Rectangle(fill: RGBA(r: 0, g: Float(i) / 50, b: 0)).flexGrow(1) }
}

/// Body и content ForEach под трекингом, но без чтений @Observable: новое значение пересобирает корень, content ForEach
/// зовётся для 50 точек (они Equatable — пропуск).
struct PlainRows: View {
  let on: Bool
  var body: some View {
    HStack(spacing: 0) {
      Rectangle(fill: on ? RGBA(r: 0, g: 1, b: 0) : RGBA(r: 1, g: 0, b: 0)).flexGrow(1)
      ForEach(0..<50) { PlainDot(i: $0) }
    }
  }
}

/// Часы сцены бенчмарка (класс: UIActor-замыкание clock — Sendable, var не захватить).
@UIActor private final class BenchClock { var now = 0.0 }

/// TimelineView, чьё содержимое читает модель на каждом кадре.
struct ObservableTimeline: View {
  let item: BenchItem
  var body: some View { TimelineView(.animation) { _ in Text("\(item.count)") } }
}

/// Свободная функция: XCTestCase не Sendable, в Task { @UIActor } его не захватить.
private func median(_ runs: Int, _ body: () -> Void) -> Double {
  var t: [Double] = []
  for _ in 0..<runs {
    let t0 = ContinuousClock.now
    body()
    let d = (ContinuousClock.now - t0).components
    t.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
  }
  return t.sorted()[runs / 2]
}

final class DeclarativeBenchmark: XCTestCase {
  /// Полная пересборка 2k: setContent (новое значение корневой view) + commit целиком.
  func testFullRebuild2k() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      var phase: Float = 0
      for _ in 0..<3 { scene.setContent(BenchGrid(phase: phase)); scene.commit(); phase += 0.1 }   // прогрев
      XCTAssertEqual(scene.tree.count, 4082)   // 4081 нода содержимого + собственная корневая нода Scene
      let allocs = MallocCounter.mallocs { scene.setContent(BenchGrid(phase: phase)); scene.commit() }
      phase += 0.1
      // Полную пересборку делает сам setContent, до commit'а (Task 8) — стадию .build он и записывает.
      // Своя медиана всё равно нужна: stats.average усредняет по окну в 120 замеров, включая прогрев,
      // и device-ассерт вешаем на неё; бюджет UIActor — на total.
      let build = median(30) { scene.setContent(BenchGrid(phase: phase)); phase += 0.1 }
      let total = median(30) { scene.setContent(BenchGrid(phase: phase)); scene.commit(); phase += 0.1 }
      let s = scene.stats
      print("declarative 2k: setContent+commit \(total * 1000) ms, build (setContent) \(build * 1000) ms, build avg \(s.average(.build) * 1000) ms, layout avg \(s.average(.layout) * 1000) ms, snapshot avg \(s.average(.snapshot) * 1000) ms, allocs \(allocs) per rebuild")
      #if !DEBUG
      XCTAssertLessThan(allocs, 500, "потерян -cross-module-optimization? без него ~4163")
      #endif
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(build, 0.002, "build 2k > 2 ms")
      XCTAssertLessThan(total, 0.004, "UIActor > 4 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// Полная пересборка 2000 composite-ячеек: CellGrid не Equatable, поэтому каждый setContent проходит
  /// по всем Cell с их @State (bind + body), а не только по примитивам, как BenchGrid.
  /// В цену входит и CellRegistry.append из Cell.body (по Binding на ячейку) — цена самого бенча, не слоя.
  func testFullRebuildComposites() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      CellRegistry.bindings.removeAll()
      let scene = Scene(viewport: SIMD2(393, 852))
      for _ in 0..<3 { scene.setContent(CellGrid()); scene.commit() }   // прогрев
      XCTAssertEqual(scene.tree.count, 4082)
      let allocs = MallocCounter.mallocs { scene.setContent(CellGrid()); scene.commit() }
      let total = median(30) { scene.setContent(CellGrid()); scene.commit() }
      print("composites 2k: \(total * 1000) ms, allocs \(allocs)")
      #if !DEBUG
      // Без Mirror на ячейку остаётся ~1 аллокация на ячейку (State.Ref при построении view) плюс замыкания
      // ForEach/Binding из CellRegistry.append (цена бенча). Было 16002 с Mirror.
      XCTAssertLessThan(allocs, 3000, "Mirror вернулся в bind?")
      #endif
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(total, 0.004, "composites 2k: UIActor > 4 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// Точечная пересборка: мутация @State одной ячейки из 2000 — ровно один вызов body.
  func testPartialRebuildOneCell() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      CellRegistry.bindings.removeAll()
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.setContent(CellGrid()); scene.commit()
      XCTAssertEqual(CellRegistry.bindings.count, 2000)
      let target = CellRegistry.bindings[1234]
      for _ in 0..<3 { target.wrappedValue.toggle(); scene.commit() }   // прогрев (invalidate → needsBuild → commit)
      let before = CellRegistry.bindings.count
      let allocs = MallocCounter.mallocs { target.wrappedValue.toggle(); scene.commit() }
      XCTAssertEqual(CellRegistry.bindings.count, before + 1, "пересобралась ровно одна ячейка")
      let t = median(30) { target.wrappedValue.toggle(); scene.commit() }
      print("partial rebuild 1 cell of 2k: \(t * 1000) ms, allocs \(allocs)")
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(t, 0.0005, "partial rebuild > 0.5 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// Решение 7 плана 24: 2000 composite-ячеек читают count своего @Observable-элемента; запись в один — ровно одна
  /// пересборка. allocs — повторная подписка пересобранной ячейки (список доступа и регистрация в registrar).
  func testObservableOneOf2000() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let items = (0..<2000).map(BenchItem.init)
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.setContent(ObservableGrid(items: items)); scene.commit()
      XCTAssertEqual(ObservableRegistry.calls, 2000)
      for _ in 0..<3 { items[1234].count += 1; scene.commit() }   // прогрев
      let before = ObservableRegistry.calls
      let allocs = MallocCounter.mallocs { items[1234].count += 1; scene.commit() }
      let rebuilt = ObservableRegistry.calls - before
      print("observable 1 of 2000 rows: rebuilt \(rebuilt), allocs \(allocs)")
      XCTAssertEqual(rebuilt, 1, "пересобралась не только читающая ячейка")
      sem.signal()
    }
    sem.wait()
  }

  /// Решение 7 плана 24: body и content ForEach под withObservationTracking без чтений — ни одной аллокации. Реконсилятор
  /// без Scene: специализированный путь setRoot, без замыкания reroot у Scene.setContent.
  func testObservableBodyNoReads() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      var r = Reconciler()
      let root = r.tree.makeNode(.zstack)
      var on = false
      for _ in 0..<3 { on.toggle(); r.setRoot(PlainRows(on: on), under: root) }   // прогрев
      let allocs = MallocCounter.mallocs { on.toggle(); r.setRoot(PlainRows(on: on), under: root) }
      print("observable body no reads allocs \(allocs)")
      #if !DEBUG
      XCTAssertEqual(allocs, 0, "трекинг без чтений аллоцирует")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// Fix-раунд 1 задачи 2 плана 24: подписки не копятся на повторах без записей — кадры TimelineView и сдвиги окна List.
  func testObservableInstalls() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let item = BenchItem(0)
      let timeline = Scene(viewport: SIMD2(393, 852))
      let clock = BenchClock()
      timeline.clock = { clock.now }
      timeline.setContent(ObservableTimeline(item: item)); timeline.commit()
      var before = ElementBox.observationInstalls
      for _ in 0..<600 { clock.now += 1.0 / 120; timeline.commit() }
      let frames = ElementBox.observationInstalls - before
      let list = Scene(viewport: SIMD2(393, 852))
      let items = (0..<10_000).map(BenchItem.init)
      list.setContent(ObservableBenchList(items: items)); list.commit()
      let scroll = list.tree.children(of: list.root)[0], id = list.tree.scroll(scroll).id
      before = ElementBox.observationInstalls
      for k in 1...100 { list.scrollOffsets.set(id, SIMD2(0, Double(k) * 30)); list.commit() }
      let shifts = ElementBox.observationInstalls - before
      print("observable installs: timeline 600 frames \(frames), list scroll 100 shifts \(shifts)")
      let row = Int(list.tree.list(list.tree.children(of: scroll)[0]).first) + 3
      before = ElementBox.observationInstalls
      for _ in 0..<30 { items[row].count += 1; list.commit() }
      let writes = ElementBox.observationInstalls - before
      print("list 30 writes to one composite row \(writes)")
      XCTAssertLessThanOrEqual(writes, 30, "запись в composite-строку переподписывает всё окно")
      XCTAssertLessThanOrEqual(frames, 1, "кадры TimelineView подписываются заново")
      sem.signal()
    }
    sem.wait()
  }

  /// Спек §4/§12: ничего не изменилось → commit не публикует кадр и не аллоцирует.
  func testQuietCommitZeroMalloc() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      for i in 0..<3 { scene.setContent(BenchGrid(phase: Float(i))); scene.commit() }
      var published = true
      let quiet = MallocCounter.mallocs { published = scene.commit() }
      XCTAssertFalse(published)
      XCTAssertEqual(quiet, 0, "тихий commit с Element-деревом аллоцирует")
      sem.signal()
    }
    sem.wait()
  }
}

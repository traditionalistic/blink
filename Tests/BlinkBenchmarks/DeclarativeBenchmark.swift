import XCTest
import Foundation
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

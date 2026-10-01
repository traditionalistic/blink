import XCTest
@testable import Blink

private struct Line: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: id % 2 == 0 ? 30 : 50) }
}

/// Лента под статус-баром и над композером (решения 2, 4, 5 плана 14): safe area, ignore и inset в работе.
private struct Chat: View {
  var ids: [Int]
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 40) { Line(id: $0) }
      .defaultScrollAnchor(.bottom)
      .ignoresSafeArea(edges: .top)
      .safeAreaInset(edge: .bottom) { Rectangle(fill: .white).frame(height: 60) }
  }
}

final class ChatBenchmark: XCTestCase {
  /// Подпроект 13: лента на 1000+ сообщений, прижатая к низу — commit дописки одного и подгрузки 40 сверху. План 14:
  /// с safe area, `.ignoresSafeArea` и `.safeAreaInset` — settleSafeArea и тихий commit без аллокаций.
  func testChatAppendAndPrepend() async {
    let (append, prepend, settle, quiet, margins) = await Task { @UIActor () -> (Double, Double, Int, Int, SIMD2<Float>) in
      func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
      // Тихие commit не прогревают дописку/подгрузку после спящего vsync-бенча. Греем сами мутации фиксированно,
      // в отдельной сцене: ниже остаются исходные 1000 строк, 21 замер и порог обобщённого пути.
      do {
        let warm = Scene(viewport: SIMD2(393, 852))
        warm.setSafeArea(Insets(top: 59, leading: 0, bottom: 34, trailing: 0))
        var ids = Array(0..<1000), next = 1000, first = 0
        warm.setContent(Chat(ids: ids))
        for _ in 0..<6 { warm.commit() }
        for _ in 0..<100 {
          ids.append(next); next += 1
          warm.setContent(Chat(ids: ids)); warm.commit()
          first -= 40
          ids.insert(contentsOf: first..<first + 40, at: 0)
          warm.setContent(Chat(ids: ids)); warm.commit()
        }
      }
      let s = Scene(viewport: SIMD2(393, 852))
      s.setSafeArea(Insets(top: 59, leading: 0, bottom: 34, trailing: 0))
      var ids = Array(0..<1000)
      s.setContent(Chat(ids: ids))
      for _ in 0..<6 { s.commit() }
      var a: [Double] = [], p: [Double] = []
      var next = 1000, first = 0
      for _ in 0..<21 {
        ids.append(next); next += 1
        let t0 = ContinuousClock.now
        s.setContent(Chat(ids: ids)); s.commit()
        a.append(seconds(ContinuousClock.now - t0))
        first -= 40
        ids.insert(contentsOf: first..<first + 40, at: 0)
        let t1 = ContinuousClock.now
        s.setContent(Chat(ids: ids)); s.commit()
        p.append(seconds(ContinuousClock.now - t1))
      }
      // Проход safe area по дереву ленты (ignore + inset → отступы скролла) — на прогретом скретче.
      var scratch = ContiguousArray<SIMD2<Float>>()
      s.tree.settleSafeArea(viewport: s.viewport, safe: s.safeArea, keyboard: s.keyboardInset, margins: &scratch)
      let settle = MallocCounter.mallocs {
        s.tree.settleSafeArea(viewport: s.viewport, safe: s.safeArea, keyboard: s.keyboardInset, margins: &scratch)
      }
      s.commit()
      let quiet = MallocCounter.mallocs { _ = s.commit() }
      let margins = s.tree.scrolls.first { $0.node != RenderTree.none }!.margins
      return (a.sorted()[10], p.sorted()[10], settle, quiet, margins)
    }.value
    print("chat 1k: append commit median \(append * 1000) ms, prepend 40 median \(prepend * 1000) ms")
    print("chat 1k safe area: settle allocs \(settle), quiet commit allocs \(quiet)")
    XCTAssertEqual(margins, SIMD2(59, 60), "лента без отступов: settle мерили вхолостую")
    XCTAssertEqual(settle, 0, "settleSafeArea аллоцирует")
    XCTAssertEqual(quiet, 0, "тихий commit с safe area аллоцирует")
    #if os(macOS) && !DEBUG
    // Perf HIGH финальной волны плана 14: List с соседом в блоке builder'а шёл обобщённым путём (TupleView на parameter
    // pack не специализируется) — 0.096 / 0.073 ms; с _Tuple2View/_Tuple3View — 0.038 / 0.015 ms на Mac. Исключение из
    // правила «asserts времени — только на устройстве» (решение re-review финальной волны плана 14): только Mac, Release,
    // BENCH, и только prepend — у него запас ~1.8× под полной нагрузкой и столько же до регрессии; append (запас ~2×
    // впритык, 1.2× до регрессии) — только печать выше.
    XCTAssertLessThan(prepend, 0.00004, "chat 1k: prepend > 0.04 ms — List с соседом снова на обобщённом пути?")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(append, 0.004, "chat 1k: append commit > 4 ms")
    XCTAssertLessThan(prepend, 0.004, "chat 1k: prepend commit > 4 ms")
    #endif
  }
}
